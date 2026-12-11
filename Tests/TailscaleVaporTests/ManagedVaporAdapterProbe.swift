// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS
import RoutingKit
import Synchronization
import Tailscale
@_spi(AdapterSupport) import TailscaleHTTPS
@_spi(AdapterSupport) import TailscaleNIO
@_spi(TestSupport) import TailscaleTestSupport
import TailscaleVapor
import Testing
import Vapor
import VaporTesting

/// Serves a Vapor application with a managed certificate on a tailnet
/// listener while `body` runs. Each request returns the certificate the
/// running server presented, so callers can observe renewal without a restart.
enum ManagedVaporAdapterProbe {
	static func withServer(
		manager: ManagedCertificate,
		root: NIOSSLCertificate,
		body: @Sendable (_ request: @Sendable () async throws -> NIOSSLCertificate) async throws -> Void
	) async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 443)
			let option = Application.ServerOption.tailnet(
				node: node,
				at: endpoint,
				transportSecurity: .managed(manager)
			)
			try await withApp(services: .init(server: option)) { app in
				app.routes.get { _ in "managed HTTPS" }
				try await withThrowingTaskGroup(of: Void.self) { group in
					defer { group.cancelAll() }
					group.addTask { try await app.run() }
					_ = try await app.server.listeningAddress
					try await body { try await request(to: endpoint, on: node, root: root) }
					group.cancelAll()
					do {
						try await group.waitForAll()
					} catch is CancellationError {
						// Cancelling the application is how the probe stops it.
					}
				}
			}
		}
	}

	private static func request(
		to endpoint: SocketEndpoint,
		on node: TailscaleNode,
		root: NIOSSLCertificate
	) async throws -> NIOSSLCertificate {
		var configuration = TLSConfiguration.makeClientConfiguration()
		configuration.trustRoots = .certificates([root])
		configuration.applicationProtocols = ["http/1.1"]
		let context = try NIOSSLContext(configuration: configuration)
		let peer = PeerCertificateRecorder()
		return try await node.withTCPConnection(to: endpoint) { stream in
			try await TCPChannelBridge().withChannel(
				stream: stream,
				on: MultiThreadedEventLoopGroup.singleton.next(),
				setup: { channel in
					channel.eventLoop.makeCompletedFuture {
						try channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: false)
						try channel.pipeline.syncOperations.addHandlers(
							NIOSSLClientHandler(context: context, serverHostname: "node.ts.net"),
							peer,
							TLSShutdownObserver()
						)
						return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
					}
				},
				body: { connection in
					try await connection.executeThenClose { inbound, outbound in
						try await outbound.write(
							ByteBuffer(string: "GET / HTTP/1.1\r\nHost: node.ts.net\r\nConnection: close\r\n\r\n")
						)
						var response = ""
						for try await bytes in inbound {
							response += String(decoding: bytes.readableBytesView, as: UTF8.self)
						}
						#expect(response.hasPrefix("HTTP/1.1 200 OK"))
						#expect(response.hasSuffix("managed HTTPS"))
						return try #require(peer.certificate.withLock { $0 })
					}
				}
			)
		}
	}
}

/// Behind the client's TLS handler: records the server's certificate when the
/// handshake completes, while that handler is certainly in the pipeline. The
/// server closes after `Connection: close`, and without half-closure the peer's
/// EOF fully closes the channel at once, removing its handlers, so a lookup made
/// while reading the response can find none.
private final class PeerCertificateRecorder: ChannelInboundHandler, Sendable {
	typealias InboundIn = ByteBuffer
	let certificate = Mutex<NIOSSLCertificate?>(nil)

	func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
		if case .handshakeCompleted? = event as? TLSUserEvent {
			let presented = try? context.pipeline.syncOperations.handler(type: NIOSSLClientHandler.self).peerCertificate
			certificate.withLock { $0 = presented }
		}
		context.fireUserInboundEventTriggered(event)
	}
}
