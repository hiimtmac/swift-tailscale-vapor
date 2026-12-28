// swift-tools-version: 6.4
// swift-format-ignore-file

import PackageDescription

let package = Package(
	name: "Hello",
	platforms: [.macOS(.v27), .iOS(.v27), .tvOS(.v27), .watchOS(.v27), .visionOS(.v27)],
	dependencies: [
		.package(url: "https://github.com/hiimtmac/swift-tailscale-service-lifecycle.git", .upToNextMinor(from: "0.1.0")),
		.package(path: "../.."),
		.package(url: "https://github.com/hiimtmac/swift-tailscale.git", .upToNextMinor(from: "0.1.0")),
		// Reviewed forks until the upstream changes are released; .swiftpm/configuration/mirrors.json
		// redirects the official URLs their manifests use.
		.package(url: "https://github.com/hiimtmac/vapor.git", revision: "de53fdb56fea461467e78601bf9ec08fed6b4415", traits: []),
		.package(url: "https://github.com/hiimtmac/swift-http-server.git", revision: "b7247c0e0ab160d9e36e8ad992d7c67d571fe4e2", traits: []),
		.package(url: "https://github.com/hiimtmac/swift-http-api-proposal.git", revision: "29ae69c9a68eff7fb739777988ea626def25583f"),
		.package(url: "https://github.com/swift-server/swift-service-lifecycle.git", exact: "2.13.0"),
		.package(url: "https://github.com/apple/swift-http-types.git", exact: "1.8.0", traits: []),
		.package(url: "https://github.com/vapor/routing-kit.git", exact: "5.0.0-beta.3"),
	],
	targets: [
		.executableTarget(
			name: "Hello",
			dependencies: [
				.product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
				.product(name: "UnixSignals", package: "swift-service-lifecycle"),
				.product(name: "TailscaleServiceLifecycle", package: "swift-tailscale-service-lifecycle"),
				.product(name: "TailscaleVapor", package: "swift-tailscale-vapor"),
				.product(name: "PlatformFoundation", package: "swift-tailscale"),
				.product(name: "Tailscale", package: "swift-tailscale"),
				.product(name: "Vapor", package: "vapor"),
				.product(name: "HTTPTypes", package: "swift-http-types"),
				.product(name: "RoutingKit", package: "routing-kit"),
			],
			resources: [.copy("www")],
			swiftSettings: [
				.strictMemorySafety(),
				.enableExperimentalFeature("Lifetimes"),
				.enableUpcomingFeature("ExistentialAny"),
				.enableUpcomingFeature("InternalImportsByDefault"),
				.enableUpcomingFeature("MemberImportVisibility"),
				.enableUpcomingFeature("ImmutableWeakCaptures"),
				.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
				.enableUpcomingFeature("InferIsolatedConformances"),
			]
		)
	],
	swiftLanguageModes: [.v6]
)

// Local development only: build these packages from neighboring checkouts.
if Context.environment["TAILSCALE_LOCAL_DEPS"] != nil {
	let localPaths = [
		"https://github.com/hiimtmac/swift-tailscale.git": "../../../swift-tailscale",
		"https://github.com/hiimtmac/swift-tailscale-service-lifecycle.git":
			"../../../swift-tailscale-service-lifecycle",
	]
	package.dependencies = package.dependencies.map { dependency in
		guard case .sourceControl(_, let url, _) = dependency.kind, let path = localPaths[url] else {
			return dependency
		}
		return .package(path: path)
	}
}
