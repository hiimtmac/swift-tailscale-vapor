// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import class Foundation.Bundle
import PlatformFoundation
import ServiceLifecycle
import Tailscale
import TailscaleServiceLifecycle
import UnixSignals
import Vapor

@main
struct Hello {
	static func main() async throws(any Error) {
		let environment = ProcessInfo.processInfo.environment
		let routes = try ExampleRoutes(directory: Bundle.module.resourceURL!.appending(path: "www"))
		if CommandLine.arguments.dropFirst().elementsEqual(["--socket"]) {
			// The same routes on OS loopback through Vapor's own server, for comparison.
			let app = try Application(.production, configuration: .init(address: .hostname("127.0.0.1", port: 8080)))
			routes.register(on: app)
			try await app.start()
			return
		}
		guard CommandLine.arguments.count == 1 else {
			print("Usage: Hello [--socket]")
			return
		}
		let node = try TailscaleNode(
			configuration: .init(
				controlURL: environment["TS_CONTROL_URL"] ?? "https://controlplane.tailscale.com",
				hostname: "vapor-example",
				ephemeral: true
			),
			authKey: environment["TS_AUTHKEY"]
		)
		do {
			try await ServiceGroup.runUntilComplete(
				services: [NodeService(node), HelloServer(node: node, routes: routes)],
				gracefulShutdownSignals: [.sigint, .sigterm]
			)
		} catch {
			// A listener can observe stack closure before run() reports its cause.
			// The joined node state preserves that initiating service failure.
			if let failure = await node.state.failure {
				print("Node service failed: \(failure)")
			}
			throw error
		}
	}
}
