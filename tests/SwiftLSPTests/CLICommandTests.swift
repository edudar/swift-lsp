import ArgumentParser
import Foundation
import Subprocess
import SwiftLSPCore
import Testing

@testable import SwiftLSP

private final class CLICommandTestBundle: NSObject {}

private func swiftLSPBinary() throws -> URL {
  let binary = Bundle(for: CLICommandTestBundle.self).bundleURL
    .deletingLastPathComponent()
    .appendingPathComponent("swift-lsp")
  try #require(FileManager.default.isExecutableFile(atPath: binary.path))
  return binary
}

private func withSwiftPMFixture(
  _ body: (URL, URL, URL) async throws -> Void
) async throws {
  let root = URL(fileURLWithPath: "/private/tmp/slsp-cli-\(UUID().uuidString)")
  let workspace = root.appendingPathComponent("project")
  let runtime = root.appendingPathComponent("ipc")
  let source = workspace.appendingPathComponent("Sources/Fixture/Source.swift")
  try FileManager.default.createDirectory(
    at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let manifest = """
    // swift-tools-version: 6.2
    import PackageDescription
    let package = Package(name: "CLIFixture", targets: [.target(name: "Fixture")])
    """
  let contents = """
    /// Returns a friendly greeting.
    func greeting() -> String { "hello" }

    let message = greeting()
    """
  try manifest.write(
    to: workspace.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
  try contents.write(to: source, atomically: true, encoding: .utf8)
  try await body(workspace, source, runtime)
}

private struct CLIProcessResult {
  let terminationStatus: TerminationStatus
  let standardOutput: String?
  let standardError: String?
}

private func runCLI(_ arguments: [String]) async throws -> CLIProcessResult {
  let binary = try swiftLSPBinary()
  let outputLimit = 256 * 1024
  let result = try await Subprocess.run(
    .path(.init(binary.path)),
    arguments: Arguments(arguments),
    input: .none,
    output: .string(limit: outputLimit),
    error: .string(limit: outputLimit)
  )
  return CLIProcessResult(
    terminationStatus: result.terminationStatus,
    standardOutput: result.standardOutput,
    standardError: result.standardError
  )
}

private func parseJSONObject(_ text: String?) throws -> [String: Any] {
  let output = try #require(text)
  return try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
}

@Test
func errorMappingCoversCLIExitContracts() throws {
  let invalid = CLIOutput.commandFailure(
    for: ValidationError("bad input"), operation: .definition)
  #expect(invalid.error.code == .invalidInput)
  #expect(invalid.error.code.exitStatus == .invalidInput)

  let position = CLIOutput.commandFailure(
    for: PositionError.nonPositiveCoordinate, operation: .hover)
  #expect(position.error.code == .invalidInput)

  let unavailable = CLIOutput.commandFailure(
    for: SessionClientError.startupTimedOut, operation: .status)
  #expect(unavailable.error.code == .sessionUnavailable)
  #expect(unavailable.error.code.exitStatus == .sessionUnavailable)

  let cancelled = CLIOutput.commandFailure(
    for: CancellationError(), operation: .symbols)
  #expect(cancelled.error.code == .cancelled)
  #expect(cancelled.error.code.exitStatus == .cancelled)
}

@Test
func sessionOptionsValidateRuntimeDirectoryAndIdleTimeout() throws {
  let valid = try SessionOptions.parse([
    "--runtime-directory", "/private/tmp/slsp-test", "--idle-seconds", "60",
  ])
  #expect(try valid.resolvedRuntimeDirectory().path == "/private/tmp/slsp-test")
  #expect(try valid.resolvedIdleTimeout() == .seconds(60))

  let relative = try SessionOptions.parse(["--runtime-directory", "relative/dir"])
  #expect(throws: ValidationError.self) { try relative.resolvedRuntimeDirectory() }

  let negativeIdle = try SessionOptions.parse(["--idle-seconds=-1"])
  #expect(throws: ValidationError.self) { try negativeIdle.resolvedIdleTimeout() }
}

@Test
func readableFormattersRenderAllPayloads() throws {
  let range = SourceRange(
    start: try SourcePosition(line: 2, column: 6),
    end: try SourcePosition(line: 2, column: 14))
  let defText = CLIOutput.formatReadable(
    DefinitionPayload(locations: [
      DefinitionLocation(file: "/workspace/Source.swift", range: range)
    ]))
  #expect(defText.contains("/workspace/Source.swift:2:6"))

  let hoverText = CLIOutput.formatReadable(
    HoverPayload(contents: "func greeting() -> String", format: .markdown, range: range))
  #expect(hoverText.contains("func greeting() -> String"))

  let symbolsText = CLIOutput.formatReadable(
    SymbolsPayload(
      file: "/workspace/Source.swift",
      symbols: [
        DocumentSymbolItem(
          name: "greeting", kind: "function", detail: "() -> String",
          range: range, selectionRange: range)
      ]))
  #expect(symbolsText.contains("greeting"))
  #expect(symbolsText.contains("function"))

  let statusText = CLIOutput.formatReadable(
    StatusPayload(
      identity: SessionIdentity(canonicalWorkspace: "/workspace", harness: .codex),
      workerPID: 12, sourceKitPID: 34, phase: .ready))
  #expect(statusText.contains("ready"))
  #expect(statusText.contains("/workspace"))
}

@Test
func cliNavigatesFixtureWorkspaceAndManagesSessionLifecycle() async throws {
  try await withSwiftPMFixture { workspace, source, runtime in
    let baseArgs = [
      "--workspace", workspace.path,
      "--harness", "codex",
      "--runtime-directory", runtime.path,
    ]
    let idleArgs = ["--idle-seconds", "120"]

    // Stop is idempotent when no session is running.
    let initialStop = try await runCLI(["stop"] + baseArgs)
    #expect(initialStop.terminationStatus == .exited(CommandExit.success.rawValue))
    let initialStopJSON = try parseJSONObject(initialStop.standardOutput)
    let initialStopData = try #require(initialStopJSON["data"] as? [String: Any])
    #expect(initialStopData["phase"] as? String == "stopped")

    defer {
      Task {
        _ = try? await runCLI(["stop"] + baseArgs)
      }
    }

    // Definition on `greeting()` call at line 4, column 15 -> declaration at line 2, column 6.
    let defResult = try await runCLI(
      ["definition"] + baseArgs + idleArgs + [
        "--file", source.path, "--line", "4", "--column", "15",
      ])
    #expect(
      defResult.terminationStatus == .exited(CommandExit.success.rawValue),
      "\(defResult.standardError ?? "")")
    let defJSON = try parseJSONObject(defResult.standardOutput)
    #expect(defJSON["schemaVersion"] as? Int == 1)
    #expect(defJSON["coordinateBase"] as? Int == 1)
    #expect(defJSON["positionEncoding"] as? String == "unicode-scalar")
    #expect(defJSON["operation"] as? String == "definition")
    #expect(defJSON["coverage"] as? String == "complete")
    let defData = try #require(defJSON["data"] as? [String: Any])
    let locations = try #require(defData["locations"] as? [[String: Any]])
    let firstLocation = try #require(locations.first)
    #expect(firstLocation["file"] as? String == source.resolvingSymlinksInPath().path)
    let firstRange = try #require(firstLocation["range"] as? [String: Any])
    let start = try #require(firstRange["start"] as? [String: Int])
    #expect(start["line"] == 2)
    #expect(start["column"] == 6)

    // Hover on `greeting()` call.
    let hoverResult = try await runCLI(
      ["hover"] + baseArgs + idleArgs + [
        "--file", source.path, "--line", "4", "--column", "15",
      ])
    #expect(hoverResult.terminationStatus == .exited(CommandExit.success.rawValue))
    let hoverJSON = try parseJSONObject(hoverResult.standardOutput)
    #expect(hoverJSON["operation"] as? String == "hover")
    let hoverData = try #require(hoverJSON["data"] as? [String: Any])
    let hoverContents = try #require(hoverData["contents"] as? String)
    #expect(hoverContents.contains("greeting"))

    // Readable output for definition.
    let readableDef = try await runCLI(
      ["definition"] + baseArgs + idleArgs + [
        "--file", source.path, "--line", "4", "--column", "15", "--format", "readable",
      ])
    #expect(readableDef.terminationStatus == .exited(CommandExit.success.rawValue))
    #expect((readableDef.standardOutput ?? "").contains(":2:6"))

    // Symbols in Source.swift.
    let symbolsResult = try await runCLI(
      ["symbols"] + baseArgs + idleArgs + ["--file", "Sources/Fixture/Source.swift"])
    #expect(symbolsResult.terminationStatus == .exited(CommandExit.success.rawValue))
    let symbolsJSON = try parseJSONObject(symbolsResult.standardOutput)
    #expect(symbolsJSON["operation"] as? String == "symbols")
    let symbolsData = try #require(symbolsJSON["data"] as? [String: Any])
    let symbolItems = try #require(symbolsData["symbols"] as? [[String: Any]])
    let names = symbolItems.compactMap { $0["name"] as? String }
    #expect(names.contains { $0.contains("greeting") })

    // Status reports running worker.
    let statusResult = try await runCLI(["status"] + baseArgs)
    #expect(statusResult.terminationStatus == .exited(CommandExit.success.rawValue))
    let statusJSON = try parseJSONObject(statusResult.standardOutput)
    let statusData = try #require(statusJSON["data"] as? [String: Any])
    #expect(statusData["phase"] as? String == "ready")
    #expect((statusData["workerPID"] as? Int) != nil)
    #expect((statusData["sourceKitPID"] as? Int) != nil)

    // Stop shuts down the running worker cleanly.
    let stopResult = try await runCLI(["stop"] + baseArgs)
    #expect(stopResult.terminationStatus == .exited(CommandExit.success.rawValue))
    let stopJSON = try parseJSONObject(stopResult.standardOutput)
    let stopData = try #require(stopJSON["data"] as? [String: Any])
    #expect(stopData["phase"] as? String == "stopping")
  }
}

@Test
func cliReportsInvalidInputWithExitCode2() async throws {
  let missingWorkspace = "/private/tmp/slsp-missing-\(UUID().uuidString)"
  let jsonFailure = try await runCLI([
    "status", "--workspace", missingWorkspace, "--harness", "codex",
  ])
  #expect(jsonFailure.terminationStatus == .exited(CommandExit.invalidInput.rawValue))
  let json = try parseJSONObject(jsonFailure.standardOutput)
  #expect(json["operation"] as? String == "status")
  let error = try #require(json["error"] as? [String: Any])
  #expect(error["code"] as? String == "invalid_input")

  let readableFailure = try await runCLI([
    "status", "--workspace", missingWorkspace, "--harness", "codex", "--format", "readable",
  ])
  #expect(readableFailure.terminationStatus == .exited(CommandExit.invalidInput.rawValue))
  #expect((readableFailure.standardOutput ?? "").isEmpty)
  #expect((readableFailure.standardError ?? "").contains("invalid_input"))
}
