// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

/// Counts connections being served, so graceful shutdown can stop accepting
/// once the connections already accepted have finished.
///
/// An actor rather than a `Mutex`: this is per-connection bookkeeping, not a
/// hot path, and contended `Mutex` handoffs are invisible to ThreadSanitizer on
/// Linux (see the RuntimeSupport mutex contention diagnostic).
actor ConnectionTracker {
	private var active = 0
	private var idleWaiters: [CheckedContinuation<Void, Never>] = []

	func enter() {
		active += 1
	}

	func leave() {
		active -= 1
		guard active == 0 else { return }
		let waiters = idleWaiters
		idleWaiters = []
		for waiter in waiters { waiter.resume() }
	}

	/// Returns once no connection is being served. Waiters are released by the
	/// last connection to leave, including connections ended by cancellation.
	func waitUntilIdle() async {
		guard active > 0 else { return }
		await withCheckedContinuation { idleWaiters.append($0) }
	}
}
