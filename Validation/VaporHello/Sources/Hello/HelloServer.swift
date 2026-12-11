// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import ServiceLifecycle
import Tailscale
import TailscaleVapor
import Vapor

/// Owns the Vapor application once the node has an address; enrollment belongs
/// to the outer group. Graceful shutdown lets in-flight requests finish.
struct HelloServer: Service {
	let node: TailscaleNode
	let routes: ExampleRoutes

	func run() async throws(any Error) {
		let endpoint: SocketEndpoint
		do {
			endpoint = try await cancelWhenGracefulShutdown { [node] in
				if case .interactiveRequired(let login) = try await node.authorization() {
					print("Authorize this node: \(login)")
				}
				return try await SocketEndpoint(address: node.ipv4Address(), port: 8080)
			}
		} catch {
			// Shutdown arrived during enrollment, before the application existed.
			if Task.isShuttingDownGracefully { return }
			throw error
		}
		let app = try Application(.production, services: .init(server: .tailnet(node: node, at: endpoint)))
		routes.register(on: app)
		try await withThrowingTaskGroup(of: Void.self) { group in
			group.addTask { try await app.run() }
			let bound = try await app.server.listeningAddress
			print("Serving http://\(bound.host ?? "?"):\(bound.port ?? 0)/index.html")
			try await group.waitForAll()
		}
	}
}
