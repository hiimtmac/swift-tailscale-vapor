// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import HTTPTypes
import Vapor

/// Axum's method fallback and empty root 404 differ from Vapor's routing errors.
struct ExampleMethodPolicy: Middleware {
	func respond(
		to request: Request,
		chainingTo next: any Responder
	) async throws -> Response {
		let path = request.url.path
		if path == "/" { return Response(status: .notFound) }
		if request.method != .get, request.method != .head, !(path == "/count" && request.method == .post) {
			return Response(status: .methodNotAllowed, headers: [.allow: path == "/count" ? "POST" : "GET,HEAD"])
		}
		return try await next.respond(to: request)
	}
}
