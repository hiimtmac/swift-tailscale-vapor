// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

@_spi(AdapterSupport) import TailscaleHTTPS
import TailscaleTestSupport
import Testing

@Suite("Vapor managed HTTPS renewal", .timeLimit(.minutes(1)))
struct ManagedCertificateAdapterTests {
	@Test("The adapter serves certificates before and after renewal")
	func renewal() async throws(any Error) {
		try await ManagedCertificateTestSupport.withRenewal { manager, root, renew in
			try await manager.ready()
			try await ManagedVaporAdapterProbe.withServer(manager: manager, root: root) { request in
				let first = try await request()
				try await renew()
				let renewed = try await request()
				#expect(renewed != first)
			}
		}
	}
}
