// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

@_spi(AdapterSupport) public import Tailscale

public enum TailnetServerError: Error, Sendable {
	/// The server is not listening: it returned or was cancelled.
	case stopped
	/// The listener's endpoint has no Vapor address representation.
	case unsupportedAddress(SocketEndpoint)
}
