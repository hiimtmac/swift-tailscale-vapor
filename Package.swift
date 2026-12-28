// swift-tools-version: 6.4
// swift-format-ignore-file

import PackageDescription

// Platforms whose Swift runtime ships with the OS. Vapor 5 requires Apple 27, so
// this package's floor is 27; core and the other adapters stay at 26.
let applePlatforms: [Platform] = [.macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS]

// APPLE_26_SUBSTITUTES selects Apple 26-compatible spellings where native Swift 6.4
// code needs Apple 27; other platforms compile the native code unchanged.
let languageSettings: [SwiftSetting] = [
	.strictMemorySafety(),
	.enableExperimentalFeature("Lifetimes"),
	.enableUpcomingFeature("ExistentialAny"),
	.enableUpcomingFeature("InternalImportsByDefault"),
	.enableUpcomingFeature("MemberImportVisibility"),
	.enableUpcomingFeature("ImmutableWeakCaptures"),
	.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
	.enableUpcomingFeature("InferIsolatedConformances"),
	.define("APPLE_26_SUBSTITUTES", .when(platforms: applePlatforms)),
]

let package = Package(
	name: "swift-tailscale-vapor",
	platforms: [
		.macOS(.v27),
		.iOS(.v27),
		.tvOS(.v27),
		.watchOS(.v27),
		.visionOS(.v27),
	],
	products: [
		.library(name: "TailscaleVapor", targets: ["TailscaleVapor"])
	],
	dependencies: [
		.package(url: "https://github.com/hiimtmac/swift-tailscale.git", .upToNextMinor(from: "0.1.0")),
		.package(url: "https://github.com/apple/swift-docc-plugin.git", from: "1.4.3"),
		.package(url: "https://github.com/apple/swift-http-types.git", from: "1.8.0", traits: []),
		.package(url: "https://github.com/apple/swift-log.git", from: "1.14.0"),
		.package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
		.package(url: "https://github.com/apple/swift-nio-extras.git", from: "1.35.5"),
		.package(url: "https://github.com/apple/swift-nio-http2.git", from: "1.46.0"),
		.package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.6"),
		.package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.13.0"),
		.package(url: "https://github.com/hiimtmac/vapor.git", revision: "de53fdb56fea461467e78601bf9ec08fed6b4415", traits: []),
		.package(url: "https://github.com/hiimtmac/swift-http-api-proposal.git", revision: "29ae69c9a68eff7fb739777988ea626def25583f"),
		.package(url: "https://github.com/hiimtmac/swift-http-server.git", revision: "b7247c0e0ab160d9e36e8ad992d7c67d571fe4e2", traits: []),
		.package(url: "https://github.com/vapor/routing-kit.git", exact: "5.0.0-beta.3"),
	],
	targets: [
		.target(
			name: "TailscaleVapor",
			dependencies: [
				.product(name: "Logging", package: "swift-log"),
				.product(name: "NIOCertificateReloading", package: "swift-nio-extras"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "NIOHTTPServer", package: "swift-http-server"),
				.product(name: "NIOPosix", package: "swift-nio"),
				.product(name: "NIOSSL", package: "swift-nio-ssl"),
				.product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
				.product(name: "Tailscale", package: "swift-tailscale"),
				.product(name: "TailscaleHTTPS", package: "swift-tailscale"),
				.product(name: "TailscaleNIO", package: "swift-tailscale"),
				.product(name: "Vapor", package: "vapor"),
			],
			swiftSettings: languageSettings
		),
		.testTarget(
			name: "TailscaleVaporTests",
			dependencies: [
				.target(name: "TailscaleVapor"),
				.product(name: "HTTPTypes", package: "swift-http-types"),
				.product(name: "Logging", package: "swift-log"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "NIOEmbedded", package: "swift-nio"),
				.product(name: "NIOHTTP2", package: "swift-nio-http2"),
				.product(name: "NIOHTTPServer", package: "swift-http-server"),
				.product(name: "NIOHTTPTypes", package: "swift-nio-extras"),
				.product(name: "NIOHTTPTypesHTTP2", package: "swift-nio-extras"),
				.product(name: "NIOPosix", package: "swift-nio"),
				.product(name: "NIOSSL", package: "swift-nio-ssl"),
				.product(name: "NIOTLS", package: "swift-nio"),
				.product(name: "PlatformFoundation", package: "swift-tailscale"),
				.product(name: "RoutingKit", package: "routing-kit"),
				.product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
				.product(name: "ServiceLifecycleTestKit", package: "swift-service-lifecycle"),
				.product(name: "Tailscale", package: "swift-tailscale"),
				.product(name: "TailscaleHTTPS", package: "swift-tailscale"),
				.product(name: "TailscaleNIO", package: "swift-tailscale"),
				.product(name: "TailscaleProxy", package: "swift-tailscale"),
				.product(name: "_TailscaleTestSupport", package: "swift-tailscale"),
				.product(name: "VaporTesting", package: "vapor"),
				.product(name: "Vapor", package: "vapor"),
			],
			resources: [
				.copy("Fixtures/www/index.html"),
				.copy("Fixtures/www/assets"),
				.copy("Fixtures/axum-responses.json"),
			],
			swiftSettings: languageSettings
		),
	],
	swiftLanguageModes: [.v6]
)

// Local development only: build these packages from neighboring checkouts.
if Context.environment["TAILSCALE_LOCAL_DEPS"] != nil {
	let localPaths = [
		"https://github.com/hiimtmac/swift-tailscale.git": "../swift-tailscale",
	]
	package.dependencies = package.dependencies.map { dependency in
		guard case .sourceControl(_, let url, _) = dependency.kind, let path = localPaths[url] else {
			return dependency
		}
		return .package(path: path)
	}
}
