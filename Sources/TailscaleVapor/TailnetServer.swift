// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

public import Logging
public import NIOCore
public import NIOHTTPServer
public import NIOPosix
import ServiceLifecycle
@_spi(AdapterSupport) public import Tailscale
@_spi(AdapterSupport) public import TailscaleHTTPS
@_spi(AdapterSupport) public import TailscaleNIO
public import Vapor

/// Serves a Vapor application on tailnet TCP listeners of an independently
/// running node, instead of OS sockets. Create it with the
/// `Application.ServerOption.tailnet(node:at:)` server option.
///
/// Each endpoint, for example the node's IPv4 and IPv6 addresses, gets its own
/// listener; they share the application and graceful shutdown.
/// Requests reach the application's ordinary routes and middleware through
/// Swift HTTP Server, and `Request.remoteAddress` is the peer's tailnet
/// address. Graceful shutdown stops accepting, lets connections finish their
/// in-flight requests for up to 30 seconds, then returns; connections still open
/// after that, such as one whose client has disappeared, are closed as on
/// cancellation. Cancellation closes every connection. The node and event-loop
/// group remain caller-owned.
public final class TailnetServer: Server {
	public let node: TailscaleNode
	public let endpoints: [SocketEndpoint]
	public let transportSecurity: TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity>
	public let maximumConnections: Int
	public let connectionTimeouts: NIOHTTPServerConfiguration.ConnectionTimeouts

	private let context: ServerContext
	private let bridge: TCPChannelBridge
	private let eventLoopGroup: any EventLoopGroup
	private let logger: Logger
	private let closeDrainTimeout: TimeAmount
	private let gracefulShutdownLimit: Duration
	private let address = ListeningAddress()

	/// Listens on every given tailnet endpoint.
	///
	/// - Parameters:
	///   - node: The running node whose listeners serve the application; it stays caller-owned.
	///   - endpoints: Tailnet addresses and ports to listen on; at least one.
	///   - context: The application's routes, middleware and responder, as Vapor passes them to its server.
	///   - transportSecurity: Plaintext HTTP, or TLS with managed or custom certificates.
	///   - maximumConnections: Connections served at once on each endpoint; further peers wait to be accepted.
	///   - connectionTimeouts: Swift HTTP Server's idle and request-read timeouts.
	///   - limits: Bounds on each connection's queued writes.
	///   - eventLoopGroup: The caller-owned group that runs the HTTP connections.
	///   - logger: Receives connection diagnostics; defaults to the calling task's `Logger.current`.
	public convenience init(
		node: TailscaleNode,
		at endpoints: [SocketEndpoint],
		context: ServerContext,
		transportSecurity: TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity> = .plaintext,
		maximumConnections: Int = 64,
		connectionTimeouts: NIOHTTPServerConfiguration.ConnectionTimeouts = .defaults,
		limits: TCPChannelBridge.Limits = .init(pendingWriteBytes: 65_536),
		eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
		logger: Logger = .current
	) {
		self.init(
			node: node,
			at: endpoints,
			context: context,
			transportSecurity: transportSecurity,
			maximumConnections: maximumConnections,
			connectionTimeouts: connectionTimeouts,
			limits: limits,
			eventLoopGroup: eventLoopGroup,
			logger: logger,
			closeDrainTimeout: TCPChannelBridge.defaultCloseDrainTimeout,
			gracefulShutdownLimit: .seconds(30)
		)
	}

	/// Listens on one tailnet endpoint.
	public convenience init(
		node: TailscaleNode,
		at endpoint: SocketEndpoint,
		context: ServerContext,
		transportSecurity: TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity> = .plaintext,
		maximumConnections: Int = 64,
		connectionTimeouts: NIOHTTPServerConfiguration.ConnectionTimeouts = .defaults,
		limits: TCPChannelBridge.Limits = .init(pendingWriteBytes: 65_536),
		eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
		logger: Logger = .current
	) {
		self.init(
			node: node,
			at: [endpoint],
			context: context,
			transportSecurity: transportSecurity,
			maximumConnections: maximumConnections,
			connectionTimeouts: connectionTimeouts,
			limits: limits,
			eventLoopGroup: eventLoopGroup,
			logger: logger
		)
	}

	init(
		node: TailscaleNode,
		at endpoints: [SocketEndpoint],
		context: ServerContext,
		transportSecurity: TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity>,
		maximumConnections: Int,
		connectionTimeouts: NIOHTTPServerConfiguration.ConnectionTimeouts,
		limits: TCPChannelBridge.Limits,
		eventLoopGroup: any EventLoopGroup,
		logger: Logger,
		closeDrainTimeout: TimeAmount,
		gracefulShutdownLimit: Duration
	) {
		precondition(!endpoints.isEmpty && maximumConnections > 0)
		self.node = node
		self.endpoints = endpoints
		self.context = context
		self.transportSecurity = transportSecurity
		self.maximumConnections = maximumConnections
		self.connectionTimeouts = connectionTimeouts
		// Swift HTTP Server reports SocketAddress.host, not the numeric ipAddress,
		// as the request's remote address.
		self.bridge = TCPChannelBridge(limits: limits, includeAddressHost: true)
		self.eventLoopGroup = eventLoopGroup
		self.logger = logger
		self.closeDrainTimeout = closeDrainTimeout
		self.gracefulShutdownLimit = gracefulShutdownLimit
	}

	/// The first endpoint's bound address as a Vapor address. Suspends until
	/// every listener is bound; throws if the server failed to start or has stopped.
	public var listeningAddress: Vapor::SocketAddress {
		get async throws { try await address.value }
	}

	/// Returns after graceful shutdown or cancellation, like Vapor's own server;
	/// listener and startup failures propagate.
	public func run() async throws {
		do {
			try await serve()
		} catch {
			// Requested cancellation reaches here wrapped by the listener scope.
			guard Task.isCancelled, Self.isCancellation(error) else {
				address.finish(error: error)
				throw error
			}
		}
		address.finish(error: TailnetServerError.stopped)
	}

	private static func isCancellation(_ error: any Error) -> Bool {
		switch error {
		case is CancellationError, NodeError.cancelled, ChannelBridgeFailure.cancelled, ManagedHTTPSError.cancelled:
			true
		case SocketScopeError<any Error>.operation(.cancelled):
			true
		case SocketScopeError<any Error>.body(let failure):
			isCancellation(failure)
		default:
			false
		}
	}

	/// Waits for a managed certificate's first issuance. False when graceful
	/// shutdown came first: there is nothing to drain yet.
	private func certificateIsReady() async throws -> Bool {
		guard case .managed(let certificate) = transportSecurity else { return true }
		return try await withThrowingTaskGroup(of: Bool.self) { group in
			defer { group.cancelAll() }
			group.addTask {
				try await certificate.ready()
				return true
			}
			group.addTask {
				try await gracefulShutdown()
				return false
			}
			return try await group.next()!
		}
	}

	private func serve() async throws {
		guard try await certificateIsReady() else { return }
		let server = try NIOHTTPServer(logger: logger, configuration: makeConfiguration())
		let handler = context.makeHTTPServerHandler()
		let connections = ConnectionTracker()
		let starting = StartingListeners(count: endpoints.count)
		try await withThrowingTaskGroup(of: Void.self) { group in
			for (index, endpoint) in endpoints.enumerated() {
				group.addTask {
					try await self.listen(at: endpoint, server: server, handler: handler, connections: connections) {
						if let first = starting.started(index: index, address: $0) { self.address.publish(first) }
					}
				}
			}
			// Graceful shutdown quiesces each connection inside Swift HTTP Server and
			// closes connections accepted after it began. Stop accepting once the
			// connections already being served have finished.
			group.addTask {
				try await gracefulShutdown()
				await connections.waitUntilIdle()
			}
			// HTTP/2 quiescing waits for the client to acknowledge GOAWAY's PING, and
			// swift-nio-http2 starts its own grace timer only after that acknowledgement,
			// so a client that has gone would hold the connection forever. Past the limit,
			// cancellation closes whatever is still open.
			let limit = gracefulShutdownLimit
			group.addTask {
				try await gracefulShutdown()
				try await Task.sleep(for: limit)
			}
			try await group.next()
			group.cancelAll()
		}
	}

	private func listen<Handler: HTTPServerRequestHandler>(
		at endpoint: SocketEndpoint,
		server: NIOHTTPServer,
		handler: Handler,
		connections: ConnectionTracker,
		onStarted: @escaping @Sendable (Vapor::SocketAddress) -> Void
	) async throws
	where
		Handler.RequestContext == NIOHTTPServer.RequestContext,
		Handler.Reader == NIOHTTPServer.Reader,
		Handler.ResponseSender == NIOHTTPServer.ResponseSender
	{
		// Listens again after a node restart closes the listener.
		try await node.withTCPListenerAcrossRestarts(at: endpoint) { listener in
			let bound = listener.localEndpoint
			guard
				let boundAddress = Vapor::SocketAddress(ipAddress: bound.address.description, port: Int(bound.port))
			else { throw TailnetServerError.unsupportedAddress(bound) }
			try await listener.acceptor.serveConnections(
				workers: self.maximumConnections,
				onStarted: { onStarted(boundAddress) },
				onConnectionFailure: { failure in
					self.logger.debug("Connection ended", metadata: ["error": "\(failure)"])
				},
				onCleanupFailure: { failure, cleanup in
					self.logger.info(
						"Connection cleanup failed",
						metadata: ["error": "\(failure)", "cleanup": "\(cleanup)"]
					)
				},
				connection: { stream throws(ChannelBridgeFailure) in
					// Leaving is awaited on every path; actor calls still run after cancellation.
					await connections.enter()
					do throws(ChannelBridgeFailure) {
						try await self.serve(stream: stream, server: server, handler: handler)
					} catch {
						await connections.leave()
						throw error
					}
					await connections.leave()
				}
			)
		}
	}

	private func serve<Handler: HTTPServerRequestHandler>(
		stream: borrowing TCPStream,
		server: NIOHTTPServer,
		handler: Handler
	) async throws(ChannelBridgeFailure)
	where
		Handler.RequestContext == NIOHTTPServer.RequestContext,
		Handler.Reader == NIOHTTPServer.Reader,
		Handler.ResponseSender == NIOHTTPServer.ResponseSender
	{
		let closeDrainTimeout = closeDrainTimeout
		let bridge = bridge
		try await bridge.withChannel(
			stream: stream,
			on: eventLoopGroup.next(),
			setup: { channel in
				channel.eventLoop.makeCompletedFuture {
					// Swift HTTP Server installs its handlers once serving starts and then
					// enables reads; no byte may reach an incomplete pipeline before that.
					try channel.syncOptions?.setOption(ChannelOptions.autoRead, value: false)
					// Swift HTTP Server expects OS socket semantics, where a peer's FIN or TLS
					// close_notify closes the connection; with half-closure enabled, HTTP/2
					// would wait instead of answering a client's close.
					try channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: false)
					// Swift HTTP Server writes a buffered body as one buffer and closes in
					// the same turn as its last write, as it may on an OS socket.
					try bridge.addWriteSlicing(to: channel, closeDrainTimeout: closeDrainTimeout)
					return channel
				}
			},
			body: { channel throws(any Error) in
				try await server.serve(acceptedChannel: channel, handler: handler)
			}
		)
	}

	private func makeConfiguration() throws -> NIOHTTPServerConfiguration {
		let transportSecurity: NIOHTTPServerConfiguration.TransportSecurity
		switch self.transportSecurity {
		case .plaintext:
			transportSecurity = .plaintext
		case .managed(let certificate):
			transportSecurity = .tls(
				credentials: .x509(.reloading(ManagedCertificateReloader(certificate: certificate)))
			)
		case .custom(let security):
			transportSecurity = security
		}
		let versions: Set<NIOHTTPServerConfiguration.HTTPVersion> =
			if case .plaintext = self.transportSecurity { [.http1_1] } else { [.http1_1, .http2] }
		// The bind target is required by the configuration but never bound: the
		// tailnet listener accepts every connection.
		var configuration = try NIOHTTPServerConfiguration(
			bindTarget: .hostAndPort(host: endpoints[0].address.description, port: Int(endpoints[0].port)),
			supportedHTTPVersions: versions,
			transportSecurity: transportSecurity
		)
		configuration.connectionTimeouts = connectionTimeouts
		return configuration
	}
}
