// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Synchronization
import Vapor

/// Collects listener start-up so the server publishes one address, the first
/// endpoint's, once every listener is bound.
final class StartingListeners: Sendable {
	private struct State {
		let count: Int
		/// A listener reopened after a node restart reports again; count it once.
		var started: Set<Int> = []
		var first: SocketAddress?
		var published = false
	}

	private let state: Mutex<State>

	init(count: Int) {
		state = Mutex(State(count: count))
	}

	/// Returns the first endpoint's address once every listener has started,
	/// the first time that happens.
	func started(
		index: Int,
		address: SocketAddress
	) -> SocketAddress? {
		state.withLock { state in
			if index == 0 { state.first = address }
			state.started.insert(index)
			guard !state.published, state.started.count == state.count else { return nil }
			state.published = true
			return state.first
		}
	}
}
