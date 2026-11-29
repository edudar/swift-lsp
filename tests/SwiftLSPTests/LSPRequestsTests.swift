import Foundation
import LanguageServerProtocol
import Synchronization
import Testing

@testable import SwiftLSP

private final class RequestPeer: Connection {
  private struct State {
    var replies: [RequestID: @Sendable (ResponseError?) -> Void] = [:]
  }
  private let state = Mutex(State())
  let requests = AsyncStream<RequestID>.makeStream()
  let cancellations = AsyncStream<RequestID>.makeStream()

  func nextRequestID() -> RequestID { .string(UUID().uuidString) }

  func send(_ notification: some NotificationType) {
    if let cancellation = notification as? CancelRequestNotification {
      cancellations.continuation.yield(cancellation.id)
    }
  }

  func send<Request: RequestType>(
    _ request: Request, id: RequestID,
    reply: @escaping @Sendable (LSPResult<Request.Response>) -> Void
  ) {
    state.withLock { state in
      state.replies[id] = { error in
        if let error {
          reply(.failure(error))
        } else if let response = ShutdownRequest.Response() as? Request.Response {
          reply(.success(response))
        } else {
          reply(.failure(.unknown("Unexpected test request")))
        }
      }
    }
    requests.continuation.yield(id)
  }

  func respond(to id: RequestID, error: ResponseError? = nil) {
    let reply = state.withLock { $0.replies.removeValue(forKey: id) }
    guard let reply else {
      Issue.record("No pending test request")
      return
    }
    reply(error)
  }
}

@Test
func typedRequestReturnsPeerResponse() async throws {
  let peer = RequestPeer()
  let requests = LSPRequests(connection: peer, maximumInFlight: 1)
  var sent = peer.requests.stream.makeAsyncIterator()
  let repetitions = 2
  for _ in 0..<repetitions {
    let task = Task { try await requests.send(ShutdownRequest()) }
    let id = try #require(await sent.next())
    peer.respond(to: id)
    _ = try await task.value
  }
}

@Test
func cancellationDoesNotCancelAnotherRequestAndAcceptsLateReply() async throws {
  let peer = RequestPeer()
  let requests = LSPRequests(connection: peer)
  var sent = peer.requests.stream.makeAsyncIterator()
  var cancelled = peer.cancellations.stream.makeAsyncIterator()
  let first = Task { try await requests.send(ShutdownRequest()) }
  let firstID = try #require(await sent.next())
  let second = Task { try await requests.send(ShutdownRequest()) }
  let secondID = try #require(await sent.next())
  first.cancel()
  await #expect(throws: CancellationError.self) { try await first.value }
  #expect(await cancelled.next() == firstID)
  peer.respond(to: secondID)
  _ = try await second.value
  peer.respond(to: firstID)
}

@Test
func deadlineCancelsOnlyItsRequestAndBoundsUnansweredWork() async throws {
  let peer = RequestPeer()
  let requests = LSPRequests(connection: peer, maximumInFlight: 1)
  var sent = peer.requests.stream.makeAsyncIterator()
  var cancelled = peer.cancellations.stream.makeAsyncIterator()
  await #expect(throws: LSPRequestError.timedOut) {
    try await requests.send(ShutdownRequest(), timeout: .zero)
  }
  let id = try #require(await sent.next())
  #expect(await cancelled.next() == id)
  await #expect(throws: LSPRequestError.capacityReached) {
    try await requests.send(ShutdownRequest())
  }
  peer.respond(to: id)
}

@Test
func peerErrorIsPropagated() async throws {
  let peer = RequestPeer()
  let requests = LSPRequests(connection: peer)
  var sent = peer.requests.stream.makeAsyncIterator()
  let task = Task { try await requests.send(ShutdownRequest()) }
  let id = try #require(await sent.next())
  let error = ResponseError.unknown("Peer rejected request")
  peer.respond(to: id, error: error)
  await #expect(throws: error) { try await task.value }
}

@Test
func alreadyCancelledCallerDoesNotConsumeCapacity() async throws {
  let peer = RequestPeer()
  let requests = LSPRequests(connection: peer, maximumInFlight: 1)
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await requests.send(ShutdownRequest())
  }
  await #expect(throws: CancellationError.self) { try await cancelled.value }
  var sent = peer.requests.stream.makeAsyncIterator()
  let next = Task { try await requests.send(ShutdownRequest()) }
  let id = try #require(await sent.next())
  peer.respond(to: id)
  _ = try await next.value
}
