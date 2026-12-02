# M1 completion and release handoff plan

Status: Draft. Derived from repository inspection at commit `b10040b`.

## Context and current baseline

M0 established feasibility using the Python prototype in `plugins/swift-lsp/`. M1 has
delivered the Swift package foundation (`SwiftLSPCore` and `SwiftLSP`), CI across macOS
15, 26, and 27 (`arm64`), and the internal workspace worker (`_worker`) that owns a
SourceKit-LSP process over a private Unix-domain socket.

Verified baseline at inspection time:

- `swift format lint --strict`: passed.
- Python protocol tests (`tests/test_session.py`): 13/13 passed.
- Swift suite (`swift test --disable-sandbox`): 67/75 passed inside Seatbelt; 8 tests
  failed due to sandbox restrictions (`EPERM` on Unix socket `connect` in `/private/tmp/`
  and SourceKit-LSP service denial). Unsandboxed CI (`scripts/ci/check.sh`) is required
  for full socket and real-server verification.

### Implemented today

- `SwiftLSPCore`: 1-based Unicode-scalar to 0-based UTF-16 position conversion
  (`SourcePosition.swift`), versioned JSON success/failure envelopes and exit codes
  (`CommandOutput.swift`), workspace/harness identity (`SessionIdentity.swift`), and
  compatibility handshake (`SessionHandshake.swift`).
- `SwiftLSP`: toolchain resolution and SHA-256 fingerprinting (`SourceKitToolchain.swift`),
  isolated SourceKit-LSP process group lifecycle (`SourceKitProcess.swift`), bounded
  cancellable request actor (`LSPRequests.swift`), framed Unix-domain socket I/O with
  same-UID `getpeereid` checks (`SocketIO.swift`, `SocketChannel.swift`,
  `SessionSockets.swift`), `flock` startup lock (`SessionAcquisition.swift`), and the
  persistent `_worker` control plane (`WorkspaceWorker.swift`, `WorkerProtocol.swift`,
  `WorkerCommand.swift`, `ClientExecutable.swift`).

## Findings and gaps

| Severity | Area | Finding / gap |
| --- | --- | --- |
| P1 | `Sources/SwiftLSP/SwiftLSP.swift:6-11` | Only the hidden `_worker` subcommand is registered. Public `definition`, `hover`, `symbols`, `status`, and session `stop` subcommands do not exist. |
| P1 | `Sources/SwiftLSP/DocumentArguments.swift`, `Sources/SwiftLSPCore/CommandOutput.swift` | Argument parsing and JSON result/error/exit contracts are tested in isolation but not wired to CLI execution, stdout JSON emission, or readable output formatting. |
| P1 | `Sources/SwiftLSP/WorkerProtocol.swift:3`, `Sources/SwiftLSP/WorkspaceWorker.swift:53-85` | `WorkerOperation` only supports `status` and `stop`. Navigation requests, saved-file synchronization (`didOpen`/`didChange`/`didClose` with monotonic versions), and LSP-to-`SourcePosition` normalization are unimplemented. |
| P1 | `Sources/SwiftLSP/WorkspaceWorker.swift:33-35` | `WorkspaceWorker.run` accepts and serves clients serially. `PLAN.md` §3 requires concurrent callers with serialized document synchronization and per-request cancellation. |
| P1 | `Sources/SwiftLSP/SessionAcquisition.swift:13`, `Sources/SwiftLSP/SessionSockets.swift:60` | Automatic worker acquisition, trusted runtime directory selection, incompatible-worker replacement, and stale-socket cleanup after a crashed worker (`EADDRINUSE` on `bind`) are unimplemented. |
| P1 | `plugins/swift-lsp/` | `plugin.json`, `.codex-plugin/plugin.json`, and `SKILL.md` still target the `0.0.5` Python prototype instead of bundling and invoking the arm64 `swift-lsp` binary (D9). |
| P2 | `Sources/SwiftLSP/DocumentArguments.swift:19-34` | Validates path syntax and workspace containment, but does not verify that `workspace` is an existing directory or `file` is an existing regular file. |
| P2 | `docs/PLAN.md`, `docs/plans/initial-release.md` | M2 (indexed navigation: `references`, `implementations`, `workspace-symbols`, D7 readiness) and M3 (clean-install harness qualification) have not started. |
| P3 | `Sources/SwiftLSP/WorkerCommand.swift:15-34`, `Sources/SwiftLSP/DocumentArguments.swift:13-20` | Workspace path validation and harness parsing are duplicated across both files. |
| P3 | `docs/PLAN.md:3,165`, `docs/plans/initial-release.md:3` | Top-level status lines are stale (`42 passing Swift tests` / uncommitted foundation) relative to `docs/DEVELOPMENT.md` (75 tests and `_worker`). |

## Commit sequence

Each item is one logical change (<= 250 changed lines target, 350 hard limit) following
interface-first, failing-test-first development (`AGENTS.md`).

- [x] **Shared workspace/file validation and result payloads**
  - Targets: `Sources/SwiftLSP/DocumentArguments.swift`, `Sources/SwiftLSP/WorkerCommand.swift`, `Sources/SwiftLSPCore/CommandOutput.swift`, `Sources/SwiftLSP/NavigationPayloads.swift` (or equivalent), `tests/SwiftLSPTests/`
  - Extract shared workspace/harness validation from `WorkerCommand.swift` and
    `DocumentArguments.swift`, and verify existing directory/regular-file checks.
  - Define `Codable` navigation payload types (`definition`, `hover`, `symbols`,
    `status`) and LSP-to-`SourcePosition` normalization helpers.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution --filter "DocumentArgumentsTests|CommandContractTests|SourcePositionTests"`

- [x] **Document synchronization and navigation in WorkspaceWorker**
  - Targets: `Sources/SwiftLSP/WorkerProtocol.swift`, `Sources/SwiftLSP/WorkspaceWorker.swift`, `Sources/SwiftLSP/DocumentStore.swift` (or equivalent), `tests/SwiftLSPTests/`
  - Add a document-state owner that tracks saved-file content hashes/timestamps and
    monotonic LSP document versions (`didOpen`/`didChange`/`didClose`).
  - Extend `WorkerProtocol` and `WorkspaceWorker` to serve `definition`, `hover`, and
    `symbols` requests against `SourceKitSession`.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution --filter "WorkspaceWorkerTests"`

- [x] **Concurrent worker client handling and per-request cancellation**
  - Targets: `Sources/SwiftLSP/WorkspaceWorker.swift`, `Sources/SwiftLSP/SessionSockets.swift`, `tests/SwiftLSPTests/WorkspaceWorkerTests.swift`
  - Decouple socket accept from request execution in `WorkspaceWorker.run` while
    serializing document synchronization and isolating per-request cancellation.
  - Add concurrent-caller and client-disconnect tests.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution --filter "WorkspaceWorkerTests|WorkerCommandTests"`

- [x] **Runtime directory selection, automatic acquisition, and stale recovery**
  - Targets: `Sources/SwiftLSP/SessionEndpoint.swift`, `Sources/SwiftLSP/SessionAcquisition.swift`, `Sources/SwiftLSP/SessionSockets.swift`, `Sources/SwiftLSP/SessionClient.swift` (or equivalent), `tests/SwiftLSPTests/`
  - Implement trusted runtime directory selection and client-side session acquisition
    using `SessionAcquisition.withAcquisitionLock`.
  - Handle `incompatible` workers (explicit stop/replace) and stale `.sock` files left
    by crashed workers, plus a shipping default idle timeout.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution --filter "SessionEndpointTests|SessionAcquisitionTests|SessionSocketsTests|WorkerCommandTests"`

- [x] **Public CLI subcommands and JSON/readable output**
  - Targets: `Sources/SwiftLSP/SwiftLSP.swift`, `Sources/SwiftLSP/DocumentArguments.swift`, `Sources/SwiftLSP/` subcommand files, `tests/SwiftLSPTests/`
  - Register `definition`, `hover`, `symbols`, `status`, and `stop` on `SwiftLSP` (D10),
    wiring `DocumentArguments`, `CommandSuccess`/`CommandFailure`, and `CommandExit`
    (0, 2, 3, 4, 5, 130).
  - Emit machine-readable JSON on stdout by default (with optional readable output) and
    diagnostics on stderr.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution`

- [x] **Plugin binary bundling, packaging, and skill update**
  - Targets: `scripts/`, `plugins/swift-lsp/plugin.json`, `plugins/swift-lsp/.codex-plugin/plugin.json`, `plugins/swift-lsp/skills/swift-definition/SKILL.md`, `docs/PLAN.md`, `docs/DEVELOPMENT.md`, `README.md`
  - Add release packaging scripts to bundle the built arm64 `swift-lsp` binary into
    `plugins/swift-lsp/` for both Antigravity and Codex (D9).
  - Update `SKILL.md` and plugin manifests (`0.1.0`) to invoke the bundled binary, and
    sync status notes in `docs/PLAN.md`, `docs/DEVELOPMENT.md`, and `README.md`.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift build -c release --disable-automatic-resolution && swift test --disable-automatic-resolution`

## Verification and M2/M3 handoff

- **M2 & M3 handoff:** After M1 verification passes, open dedicated execution steps for
  M2 (`references`, `implementations`, `workspace-symbols`, D7 index readiness) and M3
  (clean-install harness qualification on macOS 15, 26, and 27).

- **Unit and protocol tests:** Run `swift test` after every commit, covering coordinate
  normalization, file/workspace validation, concurrent worker dispatch, stale-socket
  recovery, and CLI exit/JSON contracts.
- **Full local and CI checks:** Run `bash scripts/ci/check.sh 27 6.4` unsandboxed before
  pushing, and verify all 6 jobs in `.github/workflows/build.yml` pass.
- **End-to-end fixture and harness smoke checks:** Verify `swift-lsp definition`,
  `hover`, `symbols`, `status`, and `stop` against `fixtures/navigation` with a real
  SourceKit-LSP process, then validate clean-install plugin execution in Codex CLI and
  Antigravity CLI (confirming unchanged fixture sources and zero orphaned processes).
