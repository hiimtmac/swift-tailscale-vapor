# Serve Vapor over a tailnet

This standalone example uses the public `TailscaleVapor` product to serve the Rust Axum example through ordinary Vapor 5 routes and middleware on the embedded node's IPv4 address, port 8080. It serves the same bundled page, CSS and PNG as the [Hummingbird example](../../../swift-tailscale-hummingbird/Validation/HummingbirdHello), and `POST /count` returns the previous shared counter, starting at zero. Both examples pass the same pinned Axum reference responses.

From this package's root:

```sh
swift run --package-path Validation/VaporHello Hello
```

Set `TS_AUTHKEY` in the process environment for unattended enrollment, or follow the printed login URL. `TS_CONTROL_URL` optionally selects a Headscale server whose certificate is trusted by the platform. The example uses a fresh, ephemeral node named `vapor-example`; it does not require an installed Tailscale daemon. A deployed service should persist its node identity as described in [Running a node](../../../swift-tailscale/Sources/Tailscale/TailscaleSystems.docc/Articles/RunningANode.md#manage-identity).

After `Serving http://…:8080/index.html` appears, any tailnet client can request the page, for example the [AHC Fetch example](../../../swift-tailscale-async-http-client/Validation/AsyncHTTPClientFetch):

```sh
swift run --package-path ../swift-tailscale-async-http-client/Validation/AsyncHTTPClientFetch fetch tailnet \
  http://vapor-example:8080/index.html
```

The tailnet must permit client traffic to TCP port 8080. SIGINT/SIGTERM start a graceful shutdown: the server stops accepting, lets in-flight requests finish, then the node shuts down. `Hello --socket` serves the same routes through Vapor's own server on OS loopback port 8080, without enrolling a node.

The application is an ordinary Vapor `Application`; only its server option changes:

```swift
let app = try Application(services: .init(server: .tailnet(node: node, at: endpoint)))
```

`Request.remoteAddress` is the peer's tailnet address. Vapor's request limits apply; its host, port, TLS and HTTP-version settings do not, because the tailnet listener accepts the connections. See the [adapter guide](../../Sources/TailscaleVapor/TailscaleVapor.docc/VaporGettingStarted.md) for TLS, graceful shutdown and the required provider versions.

The example pins reviewed Vapor, Swift HTTP Server and HTTP API forks by exact revision; its `.swiftpm/configuration/mirrors.json` redirects their official URLs. The reference explains the setup for other applications.
