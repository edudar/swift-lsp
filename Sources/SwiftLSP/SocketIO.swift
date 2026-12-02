import Darwin
import Dispatch
import Foundation
import Synchronization

final class SocketCancellation: Sendable {
  private let cancelled = Mutex(false)

  func cancel() { cancelled.withLock { $0 = true } }
  func check() throws {
    if cancelled.withLock({ $0 }) { throw CancellationError() }
  }
}

/// Runs bounded blocking socket operations outside the cooperative executor and actors.
func withSocketIO<Value: Sendable>(
  _ operation: @escaping @Sendable (SocketCancellation) throws -> Value
) async throws -> Value {
  let cancellation = SocketCancellation()
  return try await withTaskCancellationHandler {
    try Task.checkCancellation()
    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try operation(cancellation) })
      }
    }
  } onCancel: {
    cancellation.cancel()
  }
}

func configureSocket(_ handle: FileHandle) throws {
  let descriptor = handle.fileDescriptor
  let flags = fcntl(descriptor, F_GETFL)
  guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0,
    fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
  else { throw SocketError.system(operation: "fcntl", code: errno) }
  var enabled: Int32 = 1
  guard
    setsockopt(
      descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled,
      socklen_t(MemoryLayout.size(ofValue: enabled))) == 0
  else { throw SocketError.system(operation: "setsockopt", code: errno) }
}

func waitForSocket(
  handle: FileHandle, cancellation: SocketCancellation,
  additionalCancellations: [SocketCancellation] = [],
  events: Int16, deadline: ContinuousClock.Instant
) throws {
  while true {
    try cancellation.check()
    for extra in additionalCancellations { try extra.check() }
    let remaining = ContinuousClock.now.duration(to: deadline)
    guard remaining > .zero else { throw SocketError.timedOut }
    let cancellationPollMilliseconds: Int32 = 100
    let attosecondsPerMillisecond: Int64 = 1_000_000_000_000_000
    let milliseconds =
      remaining.components.seconds > 0
      ? cancellationPollMilliseconds
      : min(
        cancellationPollMilliseconds,
        Int32(remaining.components.attoseconds / attosecondsPerMillisecond) + 1)
    var descriptor = pollfd(fd: handle.fileDescriptor, events: events, revents: 0)
    let result = poll(&descriptor, 1, milliseconds)
    if result > 0 {
      guard descriptor.revents & Int16(POLLNVAL) == 0 else {
        throw SocketError.system(operation: "poll", code: EBADF)
      }
      return
    }
    if result < 0, errno != EINTR { throw SocketError.system(operation: "poll", code: errno) }
  }
}
