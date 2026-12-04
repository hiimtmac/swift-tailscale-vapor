// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import HTTPTypes
import RoutingKit
@_spi(TestSupport) import Tailscale
@_spi(TestSupport) import TailscaleTestSupport
import TailscaleVapor
import Testing
import Vapor
import VaporTesting

@Suite("Vapor tailnet server", .timeLimit(.minutes(1)))
struct VaporServerTests {
	@Test(
		"Routes, middleware, HTTP errors and failed clients preserve the node",
		arguments: [false, true]
	)
	func lifecycle(ipv6: Bool) async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let address = if ipv6 { try await node.ipv6Address() } else { try await node.ipv4Address() }
			let endpoint = SocketEndpoint(address: address, port: 8097)
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoint, maximumConnections: 1))) {
				app in
				app.middleware.use(MarkerMiddleware())
				app.routes.get("hello") { request in
					#expect(request.remoteAddress?.host == address.description)
					return "ordinary route"
				}
				app.routes.get("denied") { _ -> String in throw Abort(.forbidden) }
				app.routes.get("broken") { _ -> String in
					throw IntegrationProbeError.external("application failure")
				}

				try await withThrowingTaskGroup(of: Void.self) { group in
					defer { group.cancelAll() }
					group.addTask { try await app.run() }
					let bound = try await app.server.listeningAddress
					#expect(bound.port == 8097)

					// A client can disappear before sending a request without stopping service.
					try await node.withTCPConnection(to: endpoint) { _ in }
					for (path, status) in [("/hello", 200), ("/denied", 403), ("/missing", 404), ("/broken", 500)] {
						let text = try await HTTPExchange.request(path: path, to: endpoint, on: node)
						#expect(text.hasPrefix("HTTP/1.1 \(status)"))
						if path == "/hello" {
							#expect(text.lowercased().contains("x-adapter-test: middleware"))
							#expect(text.hasSuffix("ordinary route"))
						}
					}

					// Cancellation must also join a worker blocked on a partial request.
					let (partial, partialSignal) = AsyncStream<Void>.makeStream(
						bufferingPolicy: .bufferingNewest(1)
					)
					defer { partialSignal.finish() }
					group.addTask {
						do {
							try await node.withTCPConnection(to: endpoint) { stream in
								try await stream.writeAll(Array("GET /hello HTTP/1.1\r\n".utf8))
								partialSignal.yield(())
								_ = try await stream.receive()
							}
						} catch {
							if !Task.isCancelled { throw error }
						}
					}
					var partialRequest = partial.makeAsyncIterator()
					#expect(await partialRequest.next() != nil)
					group.cancelAll()
					do {
						try await group.waitForAll()
					} catch is CancellationError {
						// Cancelling the application is how this test stops it.
					}
				}
			}
			// The listener and node are reusable after the server stops.
			try await node.withTCPListener(at: endpoint) { _ in }
		}
	}

	@Test("One server listens on the node's IPv4 and IPv6 addresses")
	func dualStack() async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let endpoints = try await [
				SocketEndpoint(address: node.ipv4Address(), port: 8096),
				SocketEndpoint(address: node.ipv6Address(), port: 8096),
			]
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoints))) { app in
				app.routes.get("peer") { request in request.remoteAddress?.host ?? "unknown" }
				try await VaporStreamingTests.serving(app) {
					#expect(try await app.server.listeningAddress.host == endpoints[0].address.description)
					for endpoint in endpoints {
						let text = try await HTTPExchange.request(path: "/peer", to: endpoint, on: node)
						#expect(text.hasPrefix("HTTP/1.1 200"))
						#expect(text.hasSuffix(endpoint.address.description))
					}
				}
			}
		}
	}

	private struct MarkerMiddleware: Middleware {
		func respond(
			to request: Request,
			chainingTo next: any Responder
		) async throws -> Response {
			var response = try await next.respond(to: request)
			response.headers[HTTPField.Name("x-adapter-test")!] = "middleware"
			return response
		}
	}
}
