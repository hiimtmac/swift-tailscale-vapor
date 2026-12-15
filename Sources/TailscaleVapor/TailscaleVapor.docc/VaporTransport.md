# How tailnet connections reach Swift HTTP Server

The channel settings and handlers that let a socket-oriented HTTP server run on userspace tailnet TCP.

## Overview

Each accepted tailnet stream is a noncopyable `TCPStream` owned by its accept scope. The `TailscaleNIO` channel bridge (`TCPChannelBridge`) wraps it in a NIO channel and joins its byte pumps before the stream is released. The server then calls the fork's `serve(acceptedChannel:handler:)`, which installs the same TLS/ALPN or plaintext HTTP/1.1 pipeline Swift HTTP Server installs on a socket it bound itself.

Swift HTTP Server assumes kernel-socket behavior in three places where the bridge differs. ``TailnetServer`` adjusts each channel before serving:

| Socket behavior the server expects | Bridge behavior | Adapter response |
| --- | --- | --- |
| No input arrives before handlers exist | The bridge activates the channel before the server's handlers are installed | Accept with `autoRead` off; the server enables reads once its pipeline is complete |
| A large write is accepted and sent over time | The bridge bounds queued bytes (64 KiB by default) and fails a larger write | `WriteSlicer` passes writes on in slices |
| Close delivers what is queued | A full close keeps only writes already flushed to the bridge; `WriteSlicer` holds the rest of a large write above it | `CloseDrain` holds the close until queued bytes have entered TCP |

These choices are local to `TailscaleVapor`; the Hummingbird and gRPC adapters do not use them.

## Write slicing

Swift HTTP Server writes a buffered body as one buffer. `WriteSlicer` forwards it in slices of `min(16.5 KiB, limit / 3)` while the channel is writable and holds the rest. Slices share the framework's storage, so the slicer copies nothing; the bridge compacts a slice whose backing storage is more than twice its bytes, as it does for every write, so a small slice cannot retain a large body. The channel's high watermark is set one slice below the bridge's byte limit, so a slice always fits while the channel is writable, and draining stops only when the channel becomes unwritable, so streamed bodies keep their backpressure.

The memory held is what the framework already allocated: the transport limit does not bound a body the application built in advance.

## Close draining

A server closes a finished connection in the same event-loop turn as its last write. Like a socket close, the bridge's full close still delivers writes already flushed to it, but the slices `WriteSlicer` has not yet passed on would fail. `CloseDrain` intercepts a full close and waits, using the bridge's empty-write barrier, until everything queued has entered TCP. The wait is bounded by 10 seconds so a peer that stops reading cannot hold a worker. Delivery means the local TCP stack accepted the bytes, not that the peer acknowledged them. The Hummingbird adapter installs the same two handlers, from `TailscaleNIO`; the gRPC adapter holds no writes above the bridge and needs neither.

A transport abort cancels the drain immediately. The handler owns its deadline and unfinished completion promises, and resolves them when the pipeline is removed. A protocol handler can request a close during `channelInactive`, after the write slicer has already cleared its queue; that late barrier must still be resolved so its observers cannot retain the removed pipeline. A full close already forwarded to the bridge keeps the bridge as its completion owner.

## Half-closure

The adapter disables remote half-closure on its channels, which the bridge enables by default. Swift HTTP Server is built for sockets, where a peer's FIN or TLS `close_notify` ends the connection. With half-closure enabled, NIOSSL turned a client's `close_notify` into an input half-close that HTTP/2 did not act on, and the connection stayed open until the client gave up. As with Swift HTTP Server on sockets, a client that half-closes before reading its response loses that response.

## Peer addresses

Swift HTTP Server reports `SocketAddress.host` rather than the numeric `ipAddress` as the request's remote address. The bridge is created with its package option that fills `host` with the numeric tailnet address, so `Request.remoteAddress` carries the peer IP without any host DNS lookup.

## Provider corrections

Building the adapter surfaced two Swift HTTP Server defects that also affect ordinary sockets. The fork fixes both, with real-socket regression tests:

- After a handler had read the request, a client's `Connection: close`, or an HTTP/1.0 request without `keep-alive`, left the connection open until a timeout, because the HTTP/1-to-HTTP-types conversion drops the `Connection` header. A handler before that conversion now marks the response and closes after it (RFC 9112 §9.6).
- An HTTP/2 response larger than the peer's flow-control window was reset with `CANCEL`. NIO's HTTP/2 stream channel treats every close, including the request writer's output half-close, as a reset, while the final `END_STREAM` frame was still waiting for a window update. Request streams no longer half-close; a handler that returns without a response is still reset.

NIOSSL separately does not complete a shutdown it initiated when remote half-closure is enabled; it waits for its shutdown timeout. Test clients therefore disable half-closure, as socket clients do.

## Listener tasks

Accept workers run directly in each listener's `withTCPListener` scope and capture only the copyable `TCPAcceptor`, never the borrowed noncopyable `TCPListener`. Swift 6.4.0 through 6.4.2 crash in SIL ownership verification, instead of reporting an error, when an escaping task-group child captures a borrowed noncopyable closure parameter; `../swift-tailscale/scripts/runtime/BorrowedTaskCaptureProbe.swift` reproduces the crash without project code.
