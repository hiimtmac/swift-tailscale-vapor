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

@Suite("Vapor tailnet response delivery", .timeLimit(.minutes(1)))
struct VaporStreamingTests {
	static let size = 1_048_576

	/// Swift HTTP Server closes a `Connection: close` exchange as soon as the
	/// response is written; every queued byte must still reach the peer.
	@Test("Large responses survive the server's close", arguments: ["buffered", "streamed", "chunked"])
	func largeResponse(kind: String) async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8098)
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoint))) { app in
				app.routes.get("buffered") { _ in String(repeating: "a", count: Self.size) }
				app.routes.get("streamed") { _ in
					try Response(body: .init(stream: Self.writeChunks, count: Self.size))
				}
				app.routes.get("chunked") { _ in Response(body: .init(stream: Self.writeChunks)) }
				try await Self.serving(app) {
					let response = try await HTTPExchange.rawRequest(path: "/\(kind)", to: endpoint, on: node)
					let body = try HTTPResponseText.body(of: response)
					#expect(body.count == Self.size)
					#expect(body.allSatisfy { $0 == UInt8(ascii: "a") })
				}
			}
		}
	}

	@Test("A slow reader receives every byte while the response waits for it")
	func slowReader() async throws(any Error) {
		let size = 262_144
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8098)
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoint))) { app in
				app.routes.get("slow") { _ in
					try Response(
						body: .init(
							stream: { writer in
								let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: 16_384)
								for _ in 0..<(size / chunk.count) { try await writer.write(chunk) }
							},
							count: size
						)
					)
				}
				try await Self.serving(app) {
					let response = try await node.withTCPConnection(to: endpoint) { stream in
						try await stream.writeAll(
							Array("GET /slow HTTP/1.1\r\nHost: service.invalid\r\nConnection: close\r\n\r\n".utf8)
						)
						var bytes: [UInt8] = []
						while let chunk = try await stream.receive(maximumLength: 4096) {
							bytes.append(contentsOf: chunk)
							try await Task.sleep(for: .milliseconds(2))
						}
						return bytes
					}
					#expect(try HTTPResponseText.body(of: response).count == size)
				}
			}
		}
	}

	@Test("Request bodies reach the application")
	func requestBody() async throws(any Error) {
		try await BridgeNodeFixture.withNode { node in
			let endpoint = try await SocketEndpoint(address: node.ipv4Address(), port: 8098)
			try await withApp(services: .init(server: .tailnet(node: node, at: endpoint))) { app in
				app.routes.on(.post, "count", maxBodySize: "1mb") { request async throws -> String in
					try await "\(request.body.string()?.utf8.count ?? 0)"
				}
				try await Self.serving(app) {
					let body = [UInt8](repeating: 7, count: 300_000)
					let response = try await HTTPExchange.rawRequest(
						method: "POST",
						path: "/count",
						body: body,
						to: endpoint,
						on: node
					)
					#expect(try String(decoding: HTTPResponseText.body(of: response), as: UTF8.self) == "300000")
				}
			}
		}
	}

	static func writeChunks(_ writer: borrowing any HTTPBodyWriter & ~Escapable) async throws {
		let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: 16_384)
		for _ in 0..<(size / chunk.count) { try await writer.write(chunk) }
	}

	static func serving(
		_ app: Application,
		body: () async throws -> Void
	) async throws {
		try await withThrowingTaskGroup(of: Void.self) { group in
			defer { group.cancelAll() }
			group.addTask { try await app.run() }
			_ = try await app.server.listeningAddress
			try await body()
			group.cancelAll()
			do {
				try await group.waitForAll()
			} catch is CancellationError {
				// Cancelling the application is how these tests stop it.
			}
		}
	}
}
