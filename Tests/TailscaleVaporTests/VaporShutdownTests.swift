// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import HTTPTypes
import Logging
import RoutingKit
import ServiceLifecycle
import ServiceLifecycleTestKit
@_spi(TestSupport) import Tailscale
@_spi(TestSupport) import TailscaleTestSupport
import TailscaleVapor
import Testing
import Vapor
import VaporTesting

@Suite("Vapor tailnet graceful shutdown", .timeLimit(.minutes(1)))
struct VaporShutdownTests {
	@Test("Graceful shutdown finishes the in-flight request, then stops accepting and returns")
	func gracefulShutdown() async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8099)
			let (entered, enteredSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
			let (release, releaseSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoint))) { app in
				app.routes.get("slow") { _ async -> String in
					enteredSignal.yield(())
					var iterator = release.makeAsyncIterator()
					_ = await iterator.next()
					return "finished"
				}
				try await testGracefulShutdown { trigger in
					try await withThrowingTaskGroup(of: Void.self) { group in
						let services = ServiceGroup(services: [app], logger: Logger(label: "vapor-shutdown-test"))
						group.addTask { try await services.run() }
						_ = try await app.server.listeningAddress

						group.addTask {
							let text = try await HTTPExchange.request(path: "/slow", to: endpoint, on: node)
							#expect(text.hasPrefix("HTTP/1.1 200"))
							#expect(text.hasSuffix("finished"))
						}
						var enteredIterator = entered.makeAsyncIterator()
						#expect(await enteredIterator.next() != nil)

						trigger.triggerGracefulShutdown()
						releaseSignal.yield(())
						try await group.waitForAll()
					}
				}
				await #expect(throws: TailnetServerError.self) { try await app.server.listeningAddress }
			}
			// Every connection has been joined; the endpoint is free again.
			try await node.withTCPListener(at: endpoint) { _ in }
		}
	}

	// Swift HTTP Server used to create its listening-address promise eagerly, and only a served connection
	// completed it here, so a server stopped before any client trapped in debug builds ("leaking promise").
	@Test("Graceful shutdown returns when the server never served a connection")
	func idleShutdown() async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8097)
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoint))) { app in
				try await testGracefulShutdown { trigger in
					try await withThrowingTaskGroup(of: Void.self) { group in
						let services = ServiceGroup(
							services: [app],
							logger: Logger(label: "vapor-idle-shutdown-test")
						)
						group.addTask { try await services.run() }
						_ = try await app.server.listeningAddress
						trigger.triggerGracefulShutdown()
						try await group.waitForAll()
					}
				}
				await #expect(throws: TailnetServerError.self) { try await app.server.listeningAddress }
			}
			try await node.withTCPListener(at: endpoint) { _ in }
		}
	}
}
