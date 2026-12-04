// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import HTTPTypes
import NIOCore
import NIOHTTP2
import NIOHTTPServer
import NIOHTTPTypes
import NIOHTTPTypesHTTP2
import NIOPosix
import NIOSSL
import RoutingKit
@_spi(TestSupport) import Tailscale
@_spi(AdapterSupport) import TailscaleHTTPS
@_spi(AdapterSupport) import TailscaleNIO
@_spi(TestSupport) import TailscaleTestSupport
import TailscaleVapor
import Testing
import Vapor
import VaporTesting

@Suite("Vapor tailnet TLS", .timeLimit(.minutes(1)))
struct VaporTLSTests {
	static let largeBody = String(repeating: "x", count: 1_048_576)

	@Test(
		"TLS over userspace TCP retains trust and hostname validation",
		arguments: ["trusted", "wrong-host", "untrusted"]
	)
	func configuredTLS(mode: String) async throws(any Error) {
		let trusted = mode == "trusted"
		var clientConfiguration = TLSConfiguration.makeClientConfiguration()
		clientConfiguration.applicationProtocols = ["http/1.1"]
		if mode != "untrusted" {
			let ca = try NIOSSLCertificate(bytes: Array(TLSFixtures.ca.utf8), format: .pem)
			clientConfiguration.trustRoots = .certificates([ca])
		}
		let clientTLS = try NIOSSLContext(configuration: clientConfiguration)
		try await Self.withTLSApp { app in
			app.routes.get { request in
				#expect(request.remoteAddress?.host == "100.64.0.1")
				return Self.largeBody
			}
		} body: { node, endpoint in
			do {
				let response = try await Self.exchange(
					"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
					tls: clientTLS,
					serverHostname: mode == "wrong-host" ? "wrong.invalid" : "localhost",
					to: endpoint,
					on: node
				)
				#expect(trusted)
				#expect(response.hasPrefix("HTTP/1.1 200 OK"))
				#expect(response.hasSuffix(Self.largeBody))
			} catch {
				if trusted { throw error }
				guard case .body(let failure) = error as? SocketScopeError<any Error>,
					let failure = failure as? ChannelBridgeFailure
				else { throw error }
				switch failure {
				case .application(let cause), .transport(let cause):
					#expect(cause is NIOSSLError || cause is NIOSSLExtraError)
				default:
					Issue.record("Expected TLS verification failure, got \(failure)")
				}
			}
		}
	}

	@Test("HTTP/2 streams reach Vapor routes over TLS")
	func http2Requests() async throws(any Error) {
		var clientConfiguration = TLSConfiguration.makeClientConfiguration()
		clientConfiguration.applicationProtocols = ["h2"]
		clientConfiguration.trustRoots = try .certificates([
			NIOSSLCertificate(bytes: Array(TLSFixtures.ca.utf8), format: .pem)
		])
		let clientTLS = try NIOSSLContext(configuration: clientConfiguration)
		try await Self.withTLSApp { app in
			app.routes.get("hello") { request in
				#expect(request.version == .http2)
				return "over h2"
			}
			app.routes.get("big") { _ in Self.largeBody }
		} body: { node, endpoint in
			try await node.withTCPConnection(to: endpoint) { stream in
				try await TCPChannelBridge().withChannel(
					stream: stream,
					on: MultiThreadedEventLoopGroup.singleton.next(),
					setup: { channel in
						channel.eventLoop.makeCompletedFuture {
							// Like an OS socket client: NIOSSL does not complete a shutdown it started
							// when half-closure is enabled, and would wait for its shutdown timeout.
							try channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: false)
							let drain = TLSShutdownDrain(eventLoop: channel.eventLoop)
							try channel.pipeline.syncOperations.addHandler(drain)
							try channel.pipeline.syncOperations.addHandler(
								NIOSSLClientHandler(context: clientTLS, serverHostname: "localhost")
							)
							try channel.pipeline.syncOperations.addHandler(TLSShutdownObserver(drain: drain))
							let multiplexer = try channel.pipeline.syncOperations.configureAsyncHTTP2Pipeline(
								mode: .client
							) {
								stream in
								stream.eventLoop.makeCompletedFuture {
									try stream.pipeline.syncOperations.addHandler(
										HTTP2FramePayloadToHTTPClientCodec()
									)
									return try NIOAsyncChannel<HTTPResponsePart, HTTPRequestPart>(
										wrappingChannelSynchronously: stream
									)
								}
							}
							return (channel, multiplexer)
						}
					},
					body: { (channel: any Channel, multiplexer) in
						// Two concurrent streams share one connection.
						try await withThrowingTaskGroup(of: (String, HTTPResponse.Status?, Int).self) { group in
							for path in ["/hello", "/big"] {
								group.addTask {
									let channel = try await multiplexer.openStream { stream in
										stream.eventLoop.makeCompletedFuture {
											try stream.pipeline.syncOperations.addHandler(
												HTTP2FramePayloadToHTTPClientCodec()
											)
											return try NIOAsyncChannel<HTTPResponsePart, HTTPRequestPart>(
												wrappingChannelSynchronously: stream
											)
										}
									}
									return try await channel.executeThenClose { inbound, outbound in
										try await outbound.write(
											.head(
												HTTPRequest(
													method: .get,
													scheme: "https",
													authority: "localhost",
													path: path
												)
											)
										)
										try await outbound.write(.end(nil))
										var status: HTTPResponse.Status?
										var bytes = 0
										for try await part in inbound {
											switch part {
											case .head(let head): status = head.status
											case .body(let body): bytes += body.readableBytes
											case .end: ()
											}
										}
										return (path, status, bytes)
									}
								}
							}
							for try await (path, status, bytes) in group {
								#expect(status == .ok, "\(path)")
								#expect(bytes == (path == "/big" ? Self.largeBody.utf8.count : 7), "\(path)")
							}
						}
						// End TLS cleanly; the server answers close_notify and closes.
						try await channel.close()
					}
				)
			}
		}
	}

	/// Routes must be registered by `configure`, before the application starts.
	static func withTLSApp(
		configure: @escaping @Sendable (Application) -> Void,
		body: @escaping @Sendable (TailscaleNode, SocketEndpoint) async throws -> Void
	) async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8443)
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
			try await withApp(
				services: .init(server: .tailnet(node: node, at: endpoint, transportSecurity: security))
			) {
				app in
				configure(app)
				try await withThrowingTaskGroup(of: Void.self) { group in
					defer { group.cancelAll() }
					group.addTask { try await app.run() }
					_ = try await app.server.listeningAddress
					try await body(node, endpoint)
					group.cancelAll()
					do {
						try await group.waitForAll()
					} catch is CancellationError {
						// Cancelling the application is how these tests stop it.
					}
				}
			}
		}
	}

	static func exchange(
		_ request: String,
		tls: NIOSSLContext,
		serverHostname: String,
		to endpoint: SocketEndpoint,
		on node: TailscaleNode
	) async throws(any Error) -> String {
		let bytes = try await exchangeBytes(
			ByteBuffer(string: request),
			tls: tls,
			serverHostname: serverHostname,
			to: endpoint,
			on: node
		)
		return String(decoding: bytes, as: UTF8.self)
	}

	/// Sends `request` over TLS and reads until EOF, or until `readAtLeast` bytes arrive.
	static func exchangeBytes(
		_ request: ByteBuffer,
		tls: NIOSSLContext,
		serverHostname: String,
		to endpoint: SocketEndpoint,
		on node: TailscaleNode,
		readAtLeast: Int? = nil
	) async throws(any Error) -> [UInt8] {
		try await node.withTCPConnection(to: endpoint) { stream in
			try await TCPChannelBridge().withChannel(
				stream: stream,
				on: MultiThreadedEventLoopGroup.singleton.next(),
				setup: { channel in
					channel.eventLoop.makeCompletedFuture {
						// Like an OS socket client: NIOSSL does not complete a shutdown it started
						// when half-closure is enabled, and would wait for its shutdown timeout.
						try channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: false)
						let drain = TLSShutdownDrain(eventLoop: channel.eventLoop)
						try channel.pipeline.syncOperations.addHandler(drain)
						try channel.pipeline.syncOperations.addHandler(
							NIOSSLClientHandler(context: tls, serverHostname: serverHostname)
						)
						try channel.pipeline.syncOperations.addHandler(TLSShutdownObserver(drain: drain))
						return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
					}
				},
				body: { connection in
					try await connection.executeThenClose { inbound, outbound in
						try await outbound.write(request)
						var response: [UInt8] = []
						for try await bytes in inbound {
							response.append(contentsOf: bytes.readableBytesView)
							if let readAtLeast, response.count >= readAtLeast { break }
						}
						return response
					}
				}
			)
		}
	}
}
