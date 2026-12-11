// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

public import Logging
public import NIOCore
public import NIOHTTPServer
public import NIOPosix
@_spi(AdapterSupport) public import Tailscale
@_spi(AdapterSupport) public import TailscaleHTTPS
@_spi(AdapterSupport) public import TailscaleNIO
public import Vapor

extension Application.ServerOption {
	/// Serves the application on a tailnet TCP listener of `node` instead of
	/// an OS socket, through a ``TailnetServer``. The application's
	/// `serverConfiguration` host, port, TLS and HTTP-version settings do not
	/// apply; its request limits do.
	///
	/// ```swift
	/// let app = try Application(services: .init(server: .tailnet(node: node, at: endpoint)))
	/// ```
	public static func tailnet(
		node: TailscaleNode,
		at endpoint: SocketEndpoint,
		transportSecurity: TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity> = .plaintext,
		maximumConnections: Int = 64,
		connectionTimeouts: NIOHTTPServerConfiguration.ConnectionTimeouts = .defaults,
		limits: TCPChannelBridge.Limits = .init(pendingWriteBytes: 65_536),
		eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
		logger: Logger = .current
	) -> Self {
		.factory { context in
			TailnetServer(
				node: node,
				at: endpoint,
				context: context,
				transportSecurity: transportSecurity,
				maximumConnections: maximumConnections,
				connectionTimeouts: connectionTimeouts,
				limits: limits,
				eventLoopGroup: eventLoopGroup,
				logger: logger
			)
		}
	}

	/// Serves the application on several tailnet endpoints of `node`, such as
	/// its IPv4 and IPv6 addresses, through one ``TailnetServer``.
	public static func tailnet(
		node: TailscaleNode,
		at endpoints: [SocketEndpoint],
		transportSecurity: TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity> = .plaintext,
		maximumConnections: Int = 64,
		connectionTimeouts: NIOHTTPServerConfiguration.ConnectionTimeouts = .defaults,
		limits: TCPChannelBridge.Limits = .init(pendingWriteBytes: 65_536),
		eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
		logger: Logger = .current
	) -> Self {
		.factory { context in
			TailnetServer(
				node: node,
				at: endpoints,
				context: context,
				transportSecurity: transportSecurity,
				maximumConnections: maximumConnections,
				connectionTimeouts: connectionTimeouts,
				limits: limits,
				eventLoopGroup: eventLoopGroup,
				logger: logger
			)
		}
	}
}
