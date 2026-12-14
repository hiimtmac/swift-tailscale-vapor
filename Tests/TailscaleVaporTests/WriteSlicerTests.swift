// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import NIOCore
import NIOEmbedded
@testable import TailscaleVapor
import Testing

@Suite("Vapor write slicer half-close")
struct WriteSlicerTests {
	@Test("An output close sends unflushed writes first, then half-closes once", arguments: [false, true])
	func unflushedBeforeHalfClose(blocked: Bool) throws(any Error) {
		let (channel, recorder) = try makeChannel()
		defer { _ = try? channel.finish(acceptAlreadyClosed: true) }
		if blocked { channel.isWritable = false }
		var written = false
		channel.write(ByteBuffer(string: "abcdefgh")).assumeIsolated().whenSuccess { written = true }
		var closes = 0
		channel.close(mode: .output).assumeIsolated().whenSuccess { closes += 1 }
		channel.close(mode: .output).assumeIsolated().whenSuccess { closes += 1 }
		if blocked {
			#expect(recorder.bytes.isEmpty && recorder.outputCloses == 0)
			channel.isWritable = true
			channel.pipeline.fireChannelWritabilityChanged()
		}
		channel.embeddedEventLoop.run()
		#expect(recorder.bytes == Array("abcdefgh".utf8))
		#expect(recorder.outputCloses == 1)
		#expect(recorder.outputCloseAfterBytes)
		#expect(written)
		#expect(closes == 2)
	}

	@Test("A write after the output closes fails without reaching the transport", arguments: [false, true])
	func writeAfterHalfClose(heldBack: Bool) throws(any Error) {
		let (channel, recorder) = try makeChannel()
		defer { _ = try? channel.finish(acceptAlreadyClosed: true) }
		if heldBack { channel.write(ByteBuffer(string: "head"), promise: nil) }
		channel.close(mode: .output, promise: nil)
		var failure: (any Error)?
		channel.writeAndFlush(ByteBuffer(string: "late")).assumeIsolated().whenFailure { failure = $0 }
		channel.embeddedEventLoop.run()
		#expect(failure as? ChannelError == .outputClosed)
		#expect(recorder.bytes == (heldBack ? Array("head".utf8) : []))
		#expect(recorder.outputCloses == 1)
	}

	private func makeChannel() throws(any Error) -> (EmbeddedChannel, TransportRecorder) {
		let channel = EmbeddedChannel()
		let recorder = TransportRecorder()
		try channel.pipeline.syncOperations.addHandlers([recorder, WriteSlicer(sliceBytes: 3)])
		return (channel, recorder)
	}
}

/// Stands in for the bridge: accepts writes and output closes and records their order.
private final class TransportRecorder: ChannelOutboundHandler {
	typealias OutboundIn = ByteBuffer
	private(set) var bytes: [UInt8] = []
	private(set) var outputCloses = 0
	private(set) var outputCloseAfterBytes = true

	func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
		if outputCloses > 0 { outputCloseAfterBytes = false }
		bytes += Array(buffer: unwrapOutboundIn(data))
		promise?.succeed()
	}

	func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
		guard mode == .output else { return context.close(mode: mode, promise: promise) }
		outputCloses += 1
		promise?.succeed()
	}
}
