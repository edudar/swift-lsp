import Foundation
import SwiftLSPCore
import Testing

@Test
func successEncodesPublicCoordinatesAndPartialCoverage() throws {
  let position = try SourcePosition(line: 2, column: 3)
  let result = CommandSuccess(operation: .definition, coverage: .incomplete, data: [position])
  let json = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
  #expect(json["schemaVersion"] as? Int == 1)
  #expect(json["coordinateBase"] as? Int == 1)
  #expect(json["positionEncoding"] as? String == "unicode-scalar")
  #expect(json["coverage"] as? String == "incomplete")
  let positions = try #require(json["data"] as? [[String: Int]])
  #expect(positions == [["line": 2, "column": 3]])
  #expect(json["error"] == nil)
}

@Test
func failureHasAMachineCodeAndNoSuccessPayload() throws {
  let result = CommandFailure(
    operation: .hover, error: FailureReason(code: .sessionUnavailable, message: "Session expired")
  )
  let json = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
  let error = try #require(json["error"] as? [String: String])
  #expect(error["code"] == "session_unavailable")
  #expect(error["message"] == "Session expired")
  #expect(json["data"] == nil)
}

@Test
func failureCodesHaveDistinctExitStatuses() {
  #expect(CommandFailureCode.invalidInput.exitStatus == .invalidInput)
  #expect(CommandFailureCode.sessionUnavailable.exitStatus == .sessionUnavailable)
  #expect(CommandFailureCode.serverFailure.exitStatus == .serverFailure)
  #expect(CommandFailureCode.unsupported.exitStatus == .unsupported)
  #expect(CommandFailureCode.cancelled.exitStatus == .cancelled)
}

@Test
func harnessesDoNotShareWorkspaceIdentity() {
  let codex = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex)
  let antigravity = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .antigravity)
  #expect(codex != antigravity)
}

@Test
func workspaceQueriesReuseTheSameLogicalIdentity() {
  let first = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex)
  let second = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex)
  #expect(Set([first, second]).count == 1)
}

@Test
func differentWorkspacesHaveDifferentIdentitiesWithinOneHarness() {
  let first = SessionIdentity(canonicalWorkspace: "/workspace/first", harness: .codex)
  let second = SessionIdentity(canonicalWorkspace: "/workspace/second", harness: .codex)
  #expect(first != second)
}
