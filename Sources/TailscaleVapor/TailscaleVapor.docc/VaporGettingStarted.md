# Getting started with Vapor over Tailscale

Add the adapter and its provider forks to a package, then run a Vapor application on the node's tailnet addresses.

## Overview

Vapor 5 serves HTTP through Swift HTTP Server, which builds on the Swift HTTP API proposal. `TailscaleVapor` supplies a Vapor `Server` whose listeners are tailnet TCP listeners of an embedded node rather than operating-system sockets. Routes, middleware and request limits are ordinary Vapor code. Vapor 4 is not supported.

## Add the dependency

Select the `TailscaleVapor` product from `swift-tailscale-vapor`. Vapor is declared with `traits: []`; enable Vapor's own traits, such as `MacroRouting`, on your own Vapor dependency.

No released Vapor 5, Swift HTTP Server or HTTP API proposal version resolves in one graph with this package, and Swift HTTP Server cannot serve a connection it did not accept itself. The adapter therefore depends on reviewed forks whose branches add upstream-ready commits to the reviewed bases:

| Fork | Base | Revision | Change |
| --- | --- | --- | --- |
| `hiimtmac/swift-http-api-proposal` | `16006df` (0.3.1); branch `loosen-deps` | `29ae69c9a68eff7fb739777988ea626def25583f` | Allows swift-collections and swift-async-algorithms patch releases within 1.7.x and 1.1.x, and async-http-client `1.35.0..<1.38.0` |
| `hiimtmac/swift-http-server` | `bf598ec`, after 0.6.0 and before its move to swift-nio-http3 0.6, which Vapor 5.0.0-beta.7 does not accept yet; branch `http-integration` | `b7247c0e0ab160d9e36e8ad992d7c67d571fe4e2` | `serve(acceptedChannel:handler:)`; closes an HTTP/1.0 connection without keep-alive after its response (upstream closes after `Connection: close`); delivers HTTP/2 responses larger than the flow-control window; creates the listening-address promise only when needed, so a server stopped before any connection does not trap; requires TLS 1.2 or later; marks `Reader.State` `@usableFromInline` so release Vapor builds link on macOS under Swift Build |
| `hiimtmac/vapor` | `7bb6ad2` (5.0.0-beta.7); branch `server-factory` | `de53fdb56fea461467e78601bf9ec08fed6b4415` | `Application.ServerOption.factory` and public `ServerContext.makeHTTPServerHandler()`; relaxed swift-syntax, swift-collections and swift-distributed-tracing requirements |

Pin all three forks by exact revision in your `Package.swift`:

```swift
.package(url: "https://github.com/hiimtmac/vapor.git",
         revision: "de53fdb56fea461467e78601bf9ec08fed6b4415"),
.package(url: "https://github.com/hiimtmac/swift-http-server.git",
         revision: "b7247c0e0ab160d9e36e8ad992d7c67d571fe4e2"),
.package(url: "https://github.com/hiimtmac/swift-http-api-proposal.git",
         revision: "29ae69c9a68eff7fb739777988ea626def25583f"),
```

The forks keep the official URLs in their own manifests, so map the official URLs to the forks from your package directory. Without the mirrors the two URLs become conflicting package identities:

```sh
swift package config set-mirror --original https://github.com/vapor/vapor.git \
  --mirror https://github.com/hiimtmac/vapor.git
swift package config set-mirror --original https://github.com/swift-server/swift-http-server.git \
  --mirror https://github.com/hiimtmac/swift-http-server.git
swift package config set-mirror --original https://github.com/apple/swift-http-api-proposal.git \
  --mirror https://github.com/hiimtmac/swift-http-api-proposal.git
```

Commit `.swiftpm/configuration/mirrors.json` with your manifest; a dependency's mirrors never propagate to its consumers. `Package.resolved` records the official URLs with the fork revisions. Once the changes are released upstream, remove the fork pins and mirrors together.

## Serve the application

```swift
let app = try Application(services: .init(server: .tailnet(node: node, at: endpoint)))
app.routes.get("hello") { request in "hello \(request.remoteAddress?.host ?? "?")" }
try await app.run()
```

`Application.ServerOption.tailnet(node:at:…)` creates a ``TailnetServer`` through Vapor's server factory. The server asks the application's `ServerContext` for its request handler when it starts, after routes and middleware are final. Pass an array of endpoints, such as the node's IPv4 and IPv6 addresses, to listen on several; each gets its own listener with `maximumConnections` accept workers. ``TailnetServer/listeningAddress`` returns the first endpoint's address once every listener is bound, and throws ``TailnetServerError/stopped`` after the server has stopped.

The node and the NIO event-loop group remain yours: the server neither runs nor shuts down either one.

## What applies from Vapor's configuration

- Vapor's request limits apply.
- `serverConfiguration` host, port, TLS and HTTP-version settings do not: the tailnet listener accepts the connections. Use `transportSecurity:` instead.
- Swift HTTP Server's connection timeouts stay enabled (idle 60 s, headers 30 s, body 60 s by default) and can be changed with `connectionTimeouts:`. An idle timeout frees a bounded worker.

## Identify the peer

`Request.remoteAddress` is the peer's tailnet address. It is Vapor's own `SocketAddress` type, not NIO's, so parse its `host` with `IPAddress(_:)` and pass the result to `node.whoIs(_:)` for the device, its owner and its granted capabilities, or to `node.peer(tailnetIP:)` for the device alone; HTTP forwarding headers cannot replace it. Authorization remains the application's decision.

## Stop the server

Graceful shutdown, from Vapor or an enclosing `ServiceGroup`, stops accepting and lets each connection finish: HTTP/1 closes after its in-flight response, HTTP/2 sends `GOAWAY`, and connections accepted during shutdown close at once. The server returns when the last connection ends, or after 30 seconds, when it closes the connections still open as cancellation would. Cancellation instead closes every connection at once. In every case ``TailnetServer/run()`` returns normally, as Vapor's own server does; listener and startup failures are thrown.

The 30-second limit is not configurable yet, and it differs from Vapor, whose HTTP/2 `gracefulShutdown` setting defaults to no limit. A tailnet client can disappear with its connection open (its app or device stops), and HTTP/2 quiescing would wait for it forever: the server's `GOAWAY` ends with a `PING` that the client must acknowledge, and swift-nio-http2 starts its own grace timer (`maxGraceTime`) only after that acknowledgement. Requests still running at the limit are cut off.

This differs from the Hummingbird adapter, whose shutdown cancels in-flight requests.

## TLS

The `transportSecurity` argument takes the shared `TransportSecurity<NIOHTTPServerConfiguration.TransportSecurity>` from `TailscaleHTTPS` (import it to use the TLS cases): `.plaintext` HTTP/1.1 (the default), `.managed(certificate)` for the node's managed certificate, or `.custom(security)` for Swift HTTP Server credentials. With TLS, HTTP/1.1 and HTTP/2 are negotiated with ALPN.

`.managed(_:)` presents the node's `ManagedCertificate` through swift-nio-extras' certificate reloader, which NIOSSL consults on every handshake, so a renewed certificate is served without a restart. The server waits for the first certificate before it listens. If the current credentials have expired they are withheld and NIOSSL keeps presenting the previous ones; the Hummingbird adapter rejects the handshake in that case.

## Examples

`Validation/VaporHello` serves the Rust Axum example routes, and `../swift-tailscale-examples/vaporserver` runs a Vapor server as its own tailnet node beside the Hummingbird example server.
