// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

@_spi(TestSupport) import Tailscale

/// Raw HTTP/1.1 exchanges over a tailnet connection. Requests ask the server
/// to close after responding, so reading to EOF bounds each response.
enum HTTPExchange {
	static func request(
		method: String = "GET",
		path: String,
		body: [UInt8] = [],
		to endpoint: SocketEndpoint,
		on node: TailscaleNode
	) async throws(any Error) -> String {
		let bytes = try await rawRequest(method: method, path: path, body: body, to: endpoint, on: node)
		return String(decoding: bytes, as: UTF8.self)
	}

	static func rawRequest(
		method: String = "GET",
		path: String,
		body: [UInt8] = [],
		to endpoint: SocketEndpoint,
		on node: TailscaleNode
	) async throws(any Error) -> [UInt8] {
		try await node.withTCPConnection(to: endpoint) { stream in
			var head = "\(method) \(path) HTTP/1.1\r\nHost: service.invalid\r\nConnection: close\r\n"
			if !body.isEmpty { head += "Content-Length: \(body.count)\r\n" }
			head += "X-Forwarded-For: 203.0.113.9\r\n\r\n"
			try await stream.writeAll(Array(head.utf8) + body)
			var response: [UInt8] = []
			while let chunk = try await stream.receive() { response.append(contentsOf: chunk) }
			return response
		}
	}
}
