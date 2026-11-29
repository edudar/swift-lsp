import Foundation
import LanguageServerProtocol
import LanguageServerProtocolTransport
import Subprocess
import System
import Testing

private final class ShutdownPeer: MessageHandler {
  func handle(_ notification: some NotificationType) {}

  func handle<Request: RequestType>(
    _ request: Request,
    id: RequestID,
    reply: @Sendable @escaping (LSPResult<Request.Response>) -> Void
  ) {
    guard let response = ShutdownRequest.Response() as? Request.Response else {
      reply(.failure(.unknown("Unexpected request in dependency integration test")))
      return
    }
    reply(.success(response))
  }
}

@Test
func protocolTransportRoundTripsThroughSubprocessPipes() async throws {
  let input = Pipe()
  let output = Pipe()
  let connection = JSONRPCConnection(
    name: "dependency-round-trip",
    protocol: .lspProtocol,
    receiveFD: output.fileHandleForReading,
    sendFD: input.fileHandleForWriting
  )
  let result = try await Subprocess.run(
    .path("/bin/cat"),
    input: .fileDescriptor(
      FileDescriptor(rawValue: input.fileHandleForReading.fileDescriptor),
      closeAfterSpawningProcess: false
    ),
    output: .fileDescriptor(
      FileDescriptor(rawValue: output.fileHandleForWriting.fileDescriptor),
      closeAfterSpawningProcess: false
    ),
    error: .discarded
  ) { _ in
    try input.fileHandleForReading.close()
    try output.fileHandleForWriting.close()
    connection.start(receiveHandler: ShutdownPeer())
    defer { connection.close() }
    let response: ShutdownRequest.Response = try await withCheckedThrowingContinuation {
      continuation in
      connection.send(ShutdownRequest(), id: .number(1)) { reply in
        continuation.resume(with: reply)
      }
    }
    return response
  }
  #expect(result.terminationStatus == .exited(0))
}
