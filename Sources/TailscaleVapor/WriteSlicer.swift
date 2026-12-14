// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import NIOCore

/// Swift HTTP Server writes a buffered body as one buffer, as it may on an OS
/// socket, which accepts the write and sends it over time. The bridge instead
/// bounds queued bytes and rejects a buffer larger than its remaining budget.
/// This handler, installed next to the channel, passes buffers on in slices
/// that fit while the bridge is writable and holds the rest back. Slices share
/// the framework's storage, so this handler copies nothing; the bridge itself
/// compacts a slice whose backing storage is much larger than its bytes, so a
/// small write cannot retain a large allocation. Draining stops only when the
/// bridge becomes unwritable, so whenever protocol handlers see a writable
/// channel nothing is held back, and streamed bodies keep their backpressure.
///
/// The channel's high watermark must leave room for one slice below the
/// bridge's byte limit; ``TailnetServer`` configures both.
final class WriteSlicer: ChannelDuplexHandler {
	typealias InboundIn = ByteBuffer
	typealias InboundOut = ByteBuffer
	typealias OutboundIn = ByteBuffer
	typealias OutboundOut = ByteBuffer

	private struct PendingWrite {
		var bytes: ByteBuffer
		let promise: EventLoopPromise<Void>?
		var flushed: Bool
	}

	private let sliceBytes: Int
	private var pending = CircularBuffer<PendingWrite>()
	/// The first output close, which every later one joins. No write may follow it.
	private var outputClose: EventLoopPromise<Void>?
	/// Set while the output close waits for held-back bytes.
	private var outputCloseRequested = false

	init(sliceBytes: Int) {
		precondition(sliceBytes > 0)
		self.sliceBytes = sliceBytes
	}

	func write(
		context: ChannelHandlerContext,
		data: NIOAny,
		promise: EventLoopPromise<Void>?
	) {
		guard outputClose == nil else {
			// As a socket refuses writes after `shutdown(SHUT_WR)`.
			promise?.fail(ChannelError.outputClosed)
			return
		}
		pending.append(PendingWrite(bytes: Self.unwrapOutboundIn(data), promise: promise, flushed: false))
	}

	func flush(context: ChannelHandlerContext) {
		for index in pending.indices { pending[index].flushed = true }
		drain(context: context)
	}

	func channelWritabilityChanged(context: ChannelHandlerContext) {
		if context.channel.isWritable { drain(context: context) }
		context.fireChannelWritabilityChanged()
	}

	func close(
		context: ChannelHandlerContext,
		mode: CloseMode,
		promise: EventLoopPromise<Void>?
	) {
		switch mode {
		case .output:
			if let outputClose {
				if let promise { outputClose.futureResult.cascade(to: promise) }
				return
			}
			let closed = context.eventLoop.makePromise(of: Void.self)
			outputClose = closed
			if let promise { closed.futureResult.cascade(to: promise) }
			if pending.isEmpty {
				context.close(mode: .output, promise: closed)
			} else {
				// Half-closing is the final flush boundary, as the bridge flushes when
				// it half-closes: every write before it is sent, then the output closes.
				outputCloseRequested = true
				for index in pending.indices { pending[index].flushed = true }
				drain(context: context)
			}
		case .all:
			failPending(ChannelError.ioOnClosedChannel)
			context.close(mode: mode, promise: promise)
		default:
			context.close(mode: mode, promise: promise)
		}
	}

	func channelInactive(context: ChannelHandlerContext) {
		failPending(ChannelError.ioOnClosedChannel)
		context.fireChannelInactive()
	}

	private func drain(context: ChannelHandlerContext) {
		var wrote = false
		while let first = pending.first, first.flushed, context.channel.isWritable {
			if first.bytes.readableBytes <= sliceBytes {
				pending.removeFirst()
				context.write(Self.wrapOutboundOut(first.bytes), promise: first.promise)
			} else {
				let slice = pending[pending.startIndex].bytes.readSlice(length: sliceBytes)!
				context.write(Self.wrapOutboundOut(slice), promise: nil)
			}
			wrote = true
		}
		if wrote { context.flush() }
		if pending.isEmpty, outputCloseRequested {
			outputCloseRequested = false
			context.close(mode: .output, promise: outputClose)
		}
	}

	private func failPending(_ error: any Error) {
		let failed = pending
		pending.removeAll()
		for write in failed { write.promise?.fail(error) }
		if outputCloseRequested {
			outputCloseRequested = false
			outputClose?.fail(error)
		}
	}
}
