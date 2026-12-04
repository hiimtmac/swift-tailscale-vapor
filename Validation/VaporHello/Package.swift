// swift-tools-version: 6.4
import PackageDescription

let package = Package(
	name: "Hello",
	platforms: [.macOS(.v27), .iOS(.v27), .tvOS(.v27), .watchOS(.v27), .visionOS(.v27)],
	dependencies: [
		.package(path: "../../../swift-tailscale-service-lifecycle"),
		.package(path: "../.."),
		.package(name: "swift-tailscale", path: "../../../swift-tailscale"),
		// Reviewed forks until the upstream changes are released; .swiftpm/configuration/mirrors.json
		// redirects the official URLs their manifests use.
		.package(
			url: "https://github.com/hiimtmac/vapor.git",
			revision: "8371f3c5d5dfaa332cb236ced17195fe75b33012",
			traits: []
		),
		.package(
			url: "https://github.com/hiimtmac/swift-http-server.git",
			revision: "30ec52ba4bba98200f91ffc6c2ccd6d1c21055b9",
			traits: []
		),
		.package(
			url: "https://github.com/hiimtmac/swift-http-api-proposal.git",
			revision: "29ae69c9a68eff7fb739777988ea626def25583f"
		),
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
