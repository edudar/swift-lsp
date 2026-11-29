import Darwin
import Foundation
import Testing

@testable import SwiftLSP

private func withChannelPair(
  cancellation: SocketCancellation,
  _ operation: (SocketChannel, SocketChannel) throws -> Void
) throws {
  var descriptors: [Int32] = [-1, -1]
  try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
  let handles = descriptors.map { FileHandle(fileDescriptor: $0, closeOnDealloc: true) }
  let first = try SocketChannel(handle: handles[0], cancellation: cancellation)
  let second = try SocketChannel(handle: handles[1], cancellation: cancellation)
  let outcome = Result { try operation(first, second) }
  try first.close()
  try second.close()
  try outcome.get()
}

@Test
func privateFramesRoundTripThroughRealUnixSockets() async throws {
  try await withSocketIO { cancellation in
    try withChannelPair(cancellation: cancellation) { first, second in
      let payload = Data("{\"workspace\":\"🌊\"}".utf8)
      try first.writeFrame(payload)
      #expect(try second.readFrame() == payload)
      try second.writeFrame(Data("reply".utf8))
      #expect(try first.readFrame() == Data("reply".utf8))
    }
  }
}

@Test
func privateFrameLengthIsBigEndianByteCount() async throws {
  try await withSocketIO { cancellation in
    try withChannelPair(cancellation: cancellation) { first, second in
      try first.writeFrame(Data("🌊".utf8))
      var raw = Data()
      let frameBytes = 8
      while raw.count < frameBytes {
        let bytes = try #require(try second.handle.read(upToCount: frameBytes - raw.count))
        try #require(!bytes.isEmpty)
        raw.append(bytes)
      }
      #expect(raw == Data([0, 0, 0, 4, 0xf0, 0x9f, 0x8c, 0x8a]))
    }
  }
}

@Test(arguments: [Data(), Data(repeating: 0, count: SocketChannel.maximumFrameBytes + 1)])
func privateFrameRejectsInvalidOutgoingLengths(payload: Data) async throws {
  try await withSocketIO { cancellation in
    try withChannelPair(cancellation: cancellation) { first, _ in
      #expect(throws: SocketError.invalidFrame) { try first.writeFrame(payload) }
    }
  }
}

@Test(arguments: [Data([0, 0, 0, 0]), Data([0xff, 0xff, 0xff, 0xff])])
func privateFrameRejectsInvalidIncomingLengthWithoutReadingBody(header: Data) async throws {
  try await withSocketIO { cancellation in
    try withChannelPair(cancellation: cancellation) { first, second in
      try first.handle.write(contentsOf: header)
      #expect(throws: SocketError.invalidFrame) { try second.readFrame() }
    }
  }
}

@Test
func privateFrameImmediateDeadlineRejectsUnansweredRead() async throws {
  try await withSocketIO { cancellation in
    try withChannelPair(cancellation: cancellation) { _, second in
      #expect(throws: SocketError.timedOut) { try second.readFrame(timeout: .zero) }
    }
  }
}

@Test
func cancelledSocketScopeInterruptsWaitingRead() async throws {
  let ready = AsyncStream<Void>.makeStream()
  defer { ready.continuation.finish() }
  let task = Task {
    defer { ready.continuation.finish() }
    try await withSocketIO { cancellation in
      try withChannelPair(cancellation: cancellation) { _, second in
        ready.continuation.yield(())
        _ = try second.readFrame()
      }
    }
  }
  defer { task.cancel() }
  var events = ready.stream.makeAsyncIterator()
  guard await events.next() != nil else {
    try await task.value
    Issue.record("Socket scope ended before waiting for a frame")
    return
  }
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test
func closedPeerProducesFrameEOF() async throws {
  try await withSocketIO { cancellation in
    try withChannelPair(cancellation: cancellation) { first, second in
      try #require(shutdown(first.handle.fileDescriptor, SHUT_WR) == 0)
      #expect(throws: SocketError.peerClosed) { try second.readFrame() }
    }
  }
}

@Test
func peerReadShutdownDoesNotPreventKernelAcceptedWrite() async throws {
  try await withSocketIO { cancellation in
    try withChannelPair(cancellation: cancellation) { first, second in
      try #require(shutdown(first.handle.fileDescriptor, SHUT_RD) == 0)
      try second.writeFrame(Data("reply".utf8))
    }
  }
}

@Test
func closedPeerRejectsWritesWithoutSIGPIPE() async throws {
  try await withSocketIO { cancellation in
    var descriptors: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
    let peer = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
    let handle = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
    let channel = try SocketChannel(handle: handle, cancellation: cancellation)
    try peer.close()
    let outcome = Result {
      var enabled: Int32 = 0
      var size = socklen_t(MemoryLayout.size(ofValue: enabled))
      try #require(
        getsockopt(handle.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, &size) == 0)
      #expect(enabled == 1)
      #expect(throws: SocketError.system(operation: "send", code: EPIPE)) {
        try channel.writeFrame(Data("reply".utf8))
      }
    }
    try channel.close()
    try outcome.get()
  }
}
