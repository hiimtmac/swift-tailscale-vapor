// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Synchronization
import Vapor

/// The address a server publishes once its listener is bound. Waiters park
/// until the outcome is known; a waiter after the server stopped is told so,
/// and a cancelled waiter leaves with `CancellationError`.
final class ListeningAddress: Sendable {
	private struct State {
		var outcome: Result<SocketAddress, any Error>?
		var nextWaiter = 0
		var waiters: [Int: CheckedContinuation<SocketAddress, any Error>] = [:]
	}

	private let state = Mutex(State())

	var value: SocketAddress {
		get async throws {
			let id = state.withLock { state in
				defer { state.nextWaiter += 1 }
				return state.nextWaiter
			}
			return try await withTaskCancellationHandler {
				try await withCheckedThrowingContinuation { waiter in
					let outcome = state.withLock { state -> Result<SocketAddress, any Error>? in
						if let outcome = state.outcome { return outcome }
						// Cancellation that ran before this registration found no waiter.
						if Task.isCancelled { return .failure(CancellationError()) }
						state.waiters[id] = waiter
						return nil
					}
					if let outcome { waiter.resume(with: outcome) }
				}
			} onCancel: {
				let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
				waiter?.resume(throwing: CancellationError())
			}
		}
	}

	func publish(_ address: SocketAddress) {
		settle(.success(address))
	}

	/// Marks the listener as gone; later waiters receive `error`.
	func finish(error: any Error) {
		settle(.failure(error))
	}

	private func settle(_ outcome: Result<SocketAddress, any Error>) {
		let waiters = state.withLock { state in
			state.outcome = outcome
			defer { state.waiters = [:] }
			return state.waiters.values
		}
		for waiter in waiters { waiter.resume(with: outcome) }
	}
}
