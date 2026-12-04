// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

/// Splits a raw HTTP/1.1 response read to EOF, decoding chunked framing.
enum HTTPResponseText {
	enum ParseError: Error {
		case missingHead
		case malformedChunk
	}

	static func head(of response: [UInt8]) throws(ParseError) -> String {
		guard let end = headEnd(response) else { throw .missingHead }
		return String(decoding: response[..<end], as: UTF8.self)
	}

	static func body(of response: [UInt8]) throws(ParseError) -> [UInt8] {
		guard let end = headEnd(response) else { throw .missingHead }
		let body = Array(response[(end + 4)...])
		let head = String(decoding: response[..<end], as: UTF8.self).lowercased()
		return head.contains("transfer-encoding: chunked") ? try dechunk(body) : body
	}

	private static func headEnd(_ response: [UInt8]) -> Int? {
		let separator: [UInt8] = [13, 10, 13, 10]
		guard response.count >= 4 else { return nil }
		return (0...(response.count - 4)).first { Array(response[$0..<($0 + 4)]) == separator }
	}

	private static func dechunk(_ framed: [UInt8]) throws(ParseError) -> [UInt8] {
		var body: [UInt8] = []
		var index = 0
		while true {
			guard
				let lineEnd = (index..<max(index, framed.count - 1)).first(where: {
					framed[$0] == 13 && framed[$0 + 1] == 10
				}),
				let size = Int(String(decoding: framed[index..<lineEnd], as: UTF8.self), radix: 16)
			else { throw .malformedChunk }
			index = lineEnd + 2
			if size == 0 { return body }
			guard index + size + 2 <= framed.count else { throw .malformedChunk }
			body.append(contentsOf: framed[index..<(index + size)])
			index += size + 2
		}
	}
}
