# swift-tailscale-vapor

Serve Vapor 5 routes on a tailnet address. Configure the three reviewed provider forks and mirrors in the consuming package. [Getting started](Sources/TailscaleVapor/TailscaleVapor.docc/VaporGettingStarted.md).

## Pin a revision

This package has no tagged releases, and unlike the other swift-tailscale packages it should not be followed from `main`. It depends on reviewed provider forks that your package must pin and mirror too, so the adapter and the forks have to move together. Depend on the exact commit you tested:

```swift
.package(url: "https://github.com/hiimtmac/swift-tailscale-vapor.git", revision: "<commit>"),
```

Then pin the forks at the revisions in that commit's [getting-started table](Sources/TailscaleVapor/TailscaleVapor.docc/VaporGettingStarted.md#add-the-dependency) and configure its mirrors. To update, move the adapter revision and the fork pins in one change and resolve again.

[Third-party notices](THIRD-PARTY-NOTICES.md)
