// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import class Foundation.Bundle
import HTTPTypes
import PlatformFoundation
import RoutingKit
@_spi(TestSupport) import Tailscale
@_spi(TestSupport) import TailscaleTestSupport
import TailscaleVapor
import Testing
import Vapor
import VaporTesting

// Project-authored acceptance of examples/axum/main.rs through the Vapor
// example, against the same pinned reference responses as Hummingbird.
@Suite("tailscale-rs::examples::axum (Vapor)", .timeLimit(.minutes(1)))
struct VaporExampleParityTests {
	private struct Reference: Decodable {
		let method: String
		let path: String
		let status: Int
		let contentType: String
		let body: [UInt8]
	}

	@Test("Pinned Axum assets, MIME types, missing paths, methods and preincrement counter")
	func referenceResponses() async throws(any Error) {
		let url = try #require(Bundle.module.url(forResource: "axum-responses", withExtension: "json"))
		let responses = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
		#expect(responses.count == 21)
		try await Self.withServer { node, endpoint in
			for expected in responses {
				let response = try await HTTPExchange.rawRequest(
					method: expected.method,
					path: expected.path,
					to: endpoint,
					on: node
				)
				let head = try HTTPResponseText.head(of: response)
				let lines = head.components(separatedBy: "\r\n")
				let status = lines.first?.split(separator: " ").dropFirst().first.flatMap { Int($0) }
				let type =
					lines.first { $0.lowercased().hasPrefix("content-type:") }
					.map { String($0.dropFirst(13).drop(while: { $0 == " " || $0 == "\t" })) } ?? ""
				#expect(status == expected.status, "\(expected.method) \(expected.path)")
				#expect(type == expected.contentType, "\(expected.method) \(expected.path)")
				#expect(
					try HTTPResponseText.body(of: response) == expected.body,
					"\(expected.method) \(expected.path)"
				)
			}
		}
	}

	@Test("Concurrent POST requests increment exactly once; independent servers start at zero")
	func concurrentCounter() async throws(any Error) {
		for _ in 0..<2 {
			try await Self.withServer { node, endpoint in
				let values = try await withThrowingTaskGroup(of: String.self) { clients in
					for _ in 0..<32 {
						clients.addTask {
							let response = try await HTTPExchange.rawRequest(
								method: "POST",
								path: "/count",
								to: endpoint,
								on: node
							)
							#expect(try HTTPResponseText.head(of: response).hasPrefix("HTTP/1.1 200"))
							return try String(decoding: HTTPResponseText.body(of: response), as: UTF8.self)
						}
					}
					var values: Set<String> = []
					for try await value in clients { values.insert(value) }
					return values
				}
				#expect(values == Set((0..<32).map { "{\"count\": \($0)}" }))
			}
		}
	}

	static func withServer(
		body: @escaping @Sendable (TailscaleNode, SocketEndpoint) async throws -> Void
	) async throws(any Error) {
		let routes = try ExampleRoutes(directory: #require(Bundle.module.resourceURL))
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8099)
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoint))) { app in
				routes.register(on: app)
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
}
