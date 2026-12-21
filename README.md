# swift-tailscale-vapor

[![Swift version compatibility](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhiimtmac%2Fswift-tailscale-vapor%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/hiimtmac/swift-tailscale-vapor)
[![Platform compatibility](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhiimtmac%2Fswift-tailscale-vapor%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/hiimtmac/swift-tailscale-vapor)

Serve Vapor 5 routes on a tailnet address. Configure the three reviewed provider forks and mirrors in the consuming package. [Getting started](Sources/TailscaleVapor/TailscaleVapor.docc/VaporGettingStarted.md).

## At a glance

A minimal Vapor 5 application, moved onto the tailnet. Routes stay as they are; only the server changes. Set `TS_AUTHKEY` to an [auth key](https://login.tailscale.com/admin/settings/keys) and run it. The node joins your tailnet as `hello`, and peers can open `http://hello:8080/hello`.

```diff
 import Vapor
+import Tailscale
+import TailscaleVapor

-let app = try Application()
+let node = try TailscaleNode(configuration: .init(hostname: "hello"), authKey: NodeConfiguration.authKey())
+async let _ = node.run()
+let app = try Application(
+    services: .init(server: .tailnet(node: node, at: .init(address: try await node.ipv4Address(), port: 8080)))
+)
 app.get("hello") { _ in "Hello, world!" }
 try await app.run()
```

This is the shortest path, with no error handling, shutdown, peer identity or HTTPS. [Getting started](Sources/TailscaleVapor/TailscaleVapor.docc/VaporGettingStarted.md) covers each of those and the provider forks below.

## Pin a revision

This package has no tagged releases, and unlike the other swift-tailscale packages it should not be followed from `main`. It depends on reviewed provider forks that your package must pin and mirror too, so the adapter and the forks have to move together. Depend on the exact commit you tested:

```swift
.package(url: "https://github.com/hiimtmac/swift-tailscale-vapor.git", revision: "<commit>"),
```

Then pin the forks at the revisions in that commit's [getting-started table](Sources/TailscaleVapor/TailscaleVapor.docc/VaporGettingStarted.md#add-the-dependency) and configure its mirrors. To update, move the adapter revision and the fork pins in one change and resolve again.

[Third-party notices](THIRD-PARTY-NOTICES.md)
