import LanguageServerProtocol
import LanguageServerProtocolTransport

enum LSPRequestError: Error, Equatable {
  case timedOut
  case capacityReached
}

/// One owner for request deadlines and cancellation within an existing connection.
actor LSPRequests {
  private let connection: any Connection
  private let maximumInFlight: Int
  private struct PendingRequest {
    let deadline: Task<Void, Never>
    let fail: @Sendable (any Error) -> Void
  }
  private var pending: [RequestID: PendingRequest] = [:]
  private var inFlight: Set<RequestID> = []

  init(connection: any Connection, maximumInFlight: Int = 64) {
    self.connection = connection
    self.maximumInFlight = maximumInFlight
  }

  func send<Request: RequestType>(
    _ request: Request, timeout: Duration = .seconds(30)
  ) async throws -> Request.Response {
    try Task.checkCancellation()
    guard inFlight.count < maximumInFlight else { throw LSPRequestError.capacityReached }
    let id = connection.nextRequestID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let deadline = Task<Void, Never> { [weak self] in
          do { try await Task.sleep(for: timeout) } catch is CancellationError { return } catch {
            await self?.abort(id, error: error)
            return
          }
          await self?.abort(id, error: LSPRequestError.timedOut)
        }
        pending[id] = PendingRequest(
          deadline: deadline, fail: { continuation.resume(throwing: $0) })
        inFlight.insert(id)
        connection.send(request, id: id) { [weak self] result in
          Task { await self?.complete(id, result: result, continuation: continuation) }
        }
      }
    } onCancel: {
      Task { await self.abort(id, error: CancellationError()) }
    }
  }

  private func abort(_ id: RequestID, error: any Error) {
    guard let request = pending.removeValue(forKey: id) else { return }
    request.deadline.cancel()
    connection.send(CancelRequestNotification(id: id))
    request.fail(error)
    // The transport retains unanswered callbacks. Keep their slots occupied until reply/close.
  }

  private func complete<Response: ResponseType>(
    _ id: RequestID, result: LSPResult<Response>,
    continuation: CheckedContinuation<Response, any Error>
  ) {
    inFlight.remove(id)
    guard let request = pending.removeValue(forKey: id) else { return }
    request.deadline.cancel()
    continuation.resume(with: result)
  }

}
