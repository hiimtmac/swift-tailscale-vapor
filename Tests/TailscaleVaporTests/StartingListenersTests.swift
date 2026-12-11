// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

@testable import TailscaleVapor
import Testing
import Vapor

@Suite("Listener start-up publication")
struct StartingListenersTests {
	@Test("A listener reopened after a restart does not count for another one")
	func restartedListener() throws(any Error) {
		let starting = StartingListeners(count: 2)
		let first = try #require(SocketAddress(ipAddress: "100.64.0.1", port: 443))
		let second = try #require(SocketAddress(ipAddress: "fd7a::1", port: 443))
		#expect(starting.started(index: 0, address: first) == nil)
		// The first endpoint rebinds before the second has bound.
		#expect(starting.started(index: 0, address: first) == nil)
		#expect(starting.started(index: 1, address: second) == first)
		// Publication happens once.
		#expect(starting.started(index: 1, address: second) == nil)
	}
}
