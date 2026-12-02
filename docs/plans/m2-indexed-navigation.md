# M2: Indexed navigation and readiness handling

Status: Draft. Proposed milestone plan for review.

## Context and goal

M1 delivered document-scoped navigation (`definition`, `hover`, `symbols`), `status`,
`stop`, automatic `_worker` acquisition, and plugin packaging (`0.1.0`). M2 adds
project-wide indexed navigation: `references`, `implementations`, and
`workspace-symbols`, while enforcing `PLAN.md` D7 (separating readiness failures from
successful empty results).

## Decisions and behaviour

- **Capabilities (unsupported -> exit 5):** Check `ServerCapabilities`
  (`referencesProvider`, `implementationProvider`, `workspaceSymbolProvider`) before
  dispatching. If the server does not advertise a feature, return
  `CommandFailureCode.unsupported` (exit 5) rather than an empty result.
- **Readiness and progress signals (D7):**
  - Advertise `window.workDoneProgress = true` in `SourceKitProcess` initialization
    capabilities and handle `window/workDoneProgress/create` + `$/progress` in
    `SourceKitClient` to track active indexing / background preparation tasks.
  - Expose readiness state (idle vs. preparing/indexing, active work-done tokens, and
    advertised capabilities) in `WorkerStatus` / `StatusPayload`.
  - When an indexed query runs while indexing/preparation is active or readiness cannot
    be established, mark `coverage: .incomplete` (or fail explicitly if `--require-ready`
    is set) instead of reporting an empty search as `coverage: .complete`.
  - Do not use fixed `sleep` calls as a substitute for readiness (`initial-release.md`).
- **Bounded results and truncation:**
  - Cap returned `references`, `implementations`, and `workspace-symbols` items at a
    named default limit (e.g., 200 items, configurable up to a hard maximum via
    `--limit`), setting `coverage: .truncated` when results are clipped.
- **Cold workspaces and package builds:**
  - Document in `SKILL.md` and `README.md` that SourceKit-LSP background indexing
    operates on saved SwiftPM targets without mutating consumer sources, while
    cross-module dependency symbols may require an initial `swift build` if background
    preparation is disabled or incomplete.

## Commit sequence

Each item is one logical change (<= 250 changed lines target, 350 hard limit) following
interface-first, failing-test-first development (`AGENTS.md`).

- [x] **Indexed payload contracts, limits, and capability checks**
  - Targets: `Sources/SwiftLSPCore/CommandOutput.swift`, `Sources/SwiftLSP/NavigationPayloads.swift`, `Sources/SwiftLSP/WorkerProtocol.swift`, `tests/SwiftLSPTests/CommandContractTests.swift`
  - Add `references`, `implementations`, and `workspaceSymbols` to
    `NavigationOperation` and `WorkerOperation`, plus `ReferencesPayload`,
    `ImplementationsPayload`, `WorkspaceSymbolItem`, `WorkspaceSymbolsPayload`, and
    `IndexReadiness` on `StatusPayload`.
  - Add LSP-to-`SourcePosition` normalization and bounded truncation (`coverage: .truncated`)
    helpers for references, implementations, and workspace symbols.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution --filter "CommandContractTests"`

- [ ] **Work-done progress tracking and readiness state in SourceKitProcess**
  - Targets: `Sources/SwiftLSP/SourceKitProcess.swift`, `Sources/SwiftLSP/IndexProgressTracker.swift` (or equivalent), `tests/SwiftLSPTests/`
  - Advertise `window.workDoneProgress = true`, handle `WorkDoneProgressCreateRequest`
    and `WorkDoneProgress` notifications in `SourceKitClient`, and maintain an
    actor/mutex-isolated readiness snapshot on `SourceKitSession`.
  - Add deterministic unit tests for progress begin/report/end lifecycle, concurrent
    tokens, and capability negotiation.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution --filter "IndexProgressTests|SourceKitProcessTests"`

- [ ] **Worker indexed navigation dispatch and readiness reporting**
  - Targets: `Sources/SwiftLSP/WorkspaceWorker.swift`, `Sources/SwiftLSP/WorkerProtocol.swift`, `tests/SwiftLSPTests/WorkspaceWorkerTests.swift`
  - Handle `references`, `implementations`, and `workspaceSymbols` in `WorkspaceWorker`,
    checking advertised `ServerCapabilities` (returning `.unsupported` when absent) and
    attaching `ResultCoverage` (`complete`, `incomplete`, `truncated`) from progress
    readiness and result limits.
  - Test cross-target `references` and `implementations` against a multi-target SwiftPM
    fixture, plus unsupported-capability and bounded-limit cases.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution --filter "WorkspaceWorkerTests"`

- [ ] **Public CLI subcommands for references, implementations, and workspace-symbols**
  - Targets: `Sources/SwiftLSP/SwiftLSP.swift`, `Sources/SwiftLSP/NavigationCommands.swift`, `Sources/SwiftLSP/CLISupport.swift`, `tests/SwiftLSPTests/CLICommandTests.swift`
  - Register `references`, `implementations`, and `workspace-symbols` (`--query`,
    `--limit`, `--include-declaration` where applicable), and surface readiness/capabilities
    in `status` (both JSON and readable output).
  - Add end-to-end CLI tests covering cross-target fixture lookups, truncation, and
    exit code 5 for unsupported operations.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift test --disable-automatic-resolution`

- [ ] **Update skill guidance, plugin packaging, and milestone docs for M2**
  - Targets: `plugins/swift-lsp/skills/swift-definition/SKILL.md`, `README.md`, `docs/PLAN.md`, `docs/DEVELOPMENT.md`, `scripts/package-plugin.sh`
  - Document `references`, `implementations`, `workspace-symbols`, `coverage`
    (`complete`/`incomplete`/`truncated`), and cold-workspace / `swift build` behaviour
    in `SKILL.md`, `README.md`, and `docs/PLAN.md`.
  - Rebuild and re-stage the release binary with `scripts/package-plugin.sh`.
  - `VERIFY_CMD`: `swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests && swift build -c release --disable-automatic-resolution && swift test --disable-automatic-resolution && bash scripts/package-plugin.sh --skip-build`

## Verification

- **Unit and protocol tests:** Deterministic tests for `$/progress` token tracking,
  capability checks, truncation, and JSON payload contracts.
- **Multi-target real SourceKit-LSP tests (unsandboxed):** Verify `references` and
  `implementations` cross SwiftPM target boundaries and `workspace-symbols` resolves
  fixture symbols cleanly.
- **Full suite:** Run `bash scripts/ci/check.sh 27 6.4` unsandboxed before pushing.
