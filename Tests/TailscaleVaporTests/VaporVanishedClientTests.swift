// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import HTTPTypes
import Logging
import NIOCore
import NIOHTTP2
import NIOHTTPServer
import NIOHTTPTypes
import NIOHTTPTypesHTTP2
import NIOPosix
import NIOSSL
import RoutingKit
import ServiceLifecycle
import ServiceLifecycleTestKit
@_spi(TestSupport) import Tailscale
@_spi(AdapterSupport) import TailscaleHTTPS
@_spi(AdapterSupport) import TailscaleNIO
@_spi(TestSupport) import TailscaleTestSupport
@testable import TailscaleVapor
import Testing
import Vapor
import VaporTesting

@Suite("Vapor tailnet shutdown after a client vanishes", .timeLimit(.minutes(1)))
struct VaporVanishedClientTests {
	/// The limit under test; the deadline leaves room for TLS and close drains.
	static let limit = Duration.seconds(1)
	static let deadline = Duration.seconds(15)

	// A tailnet client that disappears (its app or device stops) never answers HTTP/2's
	// graceful shutdown. Without a limit Swift HTTP Server waits for it forever.
	@Test("Graceful shutdown finishes within the limit after a TLS client vanishes", arguments: ["h2", "http/1.1"])
	func vanishedClient(applicationProtocol: String) async throws(any Error) {
		let gate = PacketGate()
		try await BridgeNodeFixture.withNode(gate: gate) { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8445)
			let security = TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity>.custom(
				.tls(
					credentials: .x509(
						.pemBytes(
							certificateChain: Array(TLSFixtures.certificate.utf8),
							privateKey: Array(TLSFixtures.privateKey.utf8)
						)
					)
				)
			)
			let server = Application.ServerOption.factory { context in
				TailnetServer(
					node: node,
					at: [endpoint],
					context: context,
					transportSecurity: security,
					maximumConnections: 64,
					connectionTimeouts: .defaults,
					limits: .init(pendingWriteBytes: 65_536),
					eventLoopGroup: MultiThreadedEventLoopGroup.singleton,
					logger: Logger(label: "vapor-vanished-client-test"),
					closeDrainTimeout: .seconds(10),
					gracefulShutdownLimit: Self.limit
				)
			}
			try await withApp(services: .init(server: server)) { app in
				app.routes.get("hello") { _ in "hello" }
				try await testGracefulShutdown { trigger in
					try await withThrowingTaskGroup(of: Outcome.self) { group in
						let services = ServiceGroup(
							services: [app],
							logger: Logger(label: "vapor-vanished-client-test")
						)
						group.addTask {
							try await services.run()
							return .stopped
						}
						_ = try await app.server.listeningAddress
						let (responded, respondedSignal) = AsyncStream<Void>.makeStream()
						group.addTask {
							try await Self.holdConnection(
								applicationProtocol: applicationProtocol,
								to: endpoint,
								on: node
							) { respondedSignal.yield() }
							return .clientClosed
						}
						var iterator = responded.makeAsyncIterator()
						#expect(await iterator.next() != nil)
						// The client stops answering; nothing it would send reaches the server.
						gate.close()
						trigger.triggerGracefulShutdown()
						group.addTask {
							try await Task.sleep(for: Self.deadline)
							return .deadline
						}
						var outcome = try await group.next()
						// The vanished client itself never observes the close.
						if outcome == .clientClosed { outcome = try await group.next() }
						#expect(outcome == .stopped)
						group.cancelAll()
					}
				}
			}
		}
	}

	enum Outcome: Sendable {
		case stopped
		case clientClosed
		case deadline
	}

	/// Makes one request over TLS with `applicationProtocol`, calls `responded`, then keeps
	/// the connection open like an idle URLSession connection.
	static func holdConnection(
		applicationProtocol: String,
		to endpoint: SocketEndpoint,
		on node: TailscaleNode,
		responded: @escaping @Sendable () -> Void
	) async throws(any Error) {
		var configuration = TLSConfiguration.makeClientConfiguration()
		configuration.applicationProtocols = [applicationProtocol]
		configuration.trustRoots = try .certificates([
			NIOSSLCertificate(bytes: Array(TLSFixtures.ca.utf8), format: .pem)
		])
		let tls = try NIOSSLContext(configuration: configuration)
		try await node.withTCPConnection(to: endpoint) { stream in
			if applicationProtocol == "h2" {
				try await holdHTTP2(stream: stream, tls: tls, responded: responded)
			} else {
				try await holdHTTP1(stream: stream, tls: tls, responded: responded)
			}
		}
	}

	private static func holdHTTP2(
		stream: borrowing TCPStream,
		tls: NIOSSLContext,
		responded: @escaping @Sendable () -> Void
	) async throws {
		try await TCPChannelBridge().withChannel(
			stream: stream,
			on: MultiThreadedEventLoopGroup.singleton.next(),
			setup: { channel in
				channel.eventLoop.makeCompletedFuture {
					try channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: false)
					try channel.pipeline.syncOperations.addHandler(
						NIOSSLClientHandler(context: tls, serverHostname: "localhost")
					)
					let multiplexer = try channel.pipeline.syncOperations.configureAsyncHTTP2Pipeline(mode: .client) {
						stream in
						stream.eventLoop.makeCompletedFuture {
							try stream.pipeline.syncOperations.addHandler(HTTP2FramePayloadToHTTPClientCodec())
							return try NIOAsyncChannel<HTTPResponsePart, HTTPRequestPart>(
								wrappingChannelSynchronously: stream
							)
						}
					}
					return (channel, multiplexer)
				}
			},
			body: { (channel: any Channel, multiplexer) in
				let request = try await multiplexer.openStream { stream in
					stream.eventLoop.makeCompletedFuture {
						try stream.pipeline.syncOperations.addHandler(HTTP2FramePayloadToHTTPClientCodec())
						return try NIOAsyncChannel<HTTPResponsePart, HTTPRequestPart>(
							wrappingChannelSynchronously: stream
						)
					}
				}
				try await request.executeThenClose { inbound, outbound in
					try await outbound.write(
						.head(HTTPRequest(method: .get, scheme: "https", authority: "localhost", path: "/hello"))
					)
					try await outbound.write(.end(nil))
					for try await _ in inbound {}
				}
				responded()
				try await channel.closeFuture.get()
			}
		)
	}

	private static func holdHTTP1(
		stream: borrowing TCPStream,
		tls: NIOSSLContext,
		responded: @escaping @Sendable () -> Void
	) async throws {
		try await TCPChannelBridge().withChannel(
			stream: stream,
			on: MultiThreadedEventLoopGroup.singleton.next(),
			setup: { channel in
				channel.eventLoop.makeCompletedFuture {
					try channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: false)
					try channel.pipeline.syncOperations.addHandler(
						NIOSSLClientHandler(context: tls, serverHostname: "localhost")
					)
					return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
				}
			},
			body: { (connection: NIOAsyncChannel<ByteBuffer, ByteBuffer>) in
				try await connection.executeThenClose { inbound, outbound in
					// Keep-alive: the connection stays open after the response.
					try await outbound.write(ByteBuffer(string: "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"))
					var received = ""
					var parts = inbound.makeAsyncIterator()
					while let part = try await parts.next() {
						received += String(buffer: part)
						if received.hasSuffix("hello") { break }
					}
					responded()
					while try await parts.next() != nil {}
				}
			}
		)
	}
}
