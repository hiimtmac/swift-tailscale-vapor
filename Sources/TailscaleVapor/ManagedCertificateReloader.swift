// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import NIOCertificateReloading
import NIOSSL
@_spi(AdapterSupport) import TailscaleHTTPS

/// Presents a managed certificate through swift-nio-extras' reloading hook,
/// which NIOSSL consults for each handshake.
struct ManagedCertificateReloader: CertificateReloader {
	let certificate: ManagedCertificate

	var sslContextConfigurationOverride: NIOSSLContextConfigurationOverride {
		var override = NIOSSLContextConfigurationOverride()
		if let credentials = certificate.credentials() {
			override.certificateChain = credentials.chain
			override.privateKey = .privateKey(credentials.privateKey)
		}
		return override
	}
}
