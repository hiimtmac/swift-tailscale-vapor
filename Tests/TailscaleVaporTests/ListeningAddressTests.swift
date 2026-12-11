// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Testing
import Vapor

@testable import TailscaleVapor

@Suite("Vapor listening address waiters", .timeLimit(.minutes(1)))
struct ListeningAddressTests {
	/// A task awaiting the address of a server that never runs must still be
	/// cancellable, whether it is cancelled before or after it parks.
	@Test("A cancelled waiter leaves with CancellationError", arguments: [false, true])
	func cancelledWaiter(parked: Bool) async throws {
		let address = ListeningAddress()
		let waiter = Task { try await address.value }
		if parked { try await Task.sleep(for: .milliseconds(50)) }
		waiter.cancel()
		await #expect(throws: CancellationError.self) { try await waiter.value }
		// The cancelled waiter was removed; settling later resumes nobody twice.
		address.finish(error: CancellationError())
	}
}
