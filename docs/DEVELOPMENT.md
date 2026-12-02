# Development

## M1 Swift foundation

The root Swift package uses tools version 6.2, Swift 6 language mode, and a macOS 15
minimum deployment target. Develop on macOS 27; distribution remains arm64-only for
macOS 15, 26, and 27. Do not infer runtime compatibility from the deployment flag alone.

| Package | Selected version | Role |
| --- | --- | --- |
| swift-argument-parser | 1.8.2 | CLI parsing |
| swift-tools-protocols | 0.0.10 | LSP models and transport |
| swift-subprocess | 1.0.2 | Process execution |
| swift-system | 1.9.0 | Resolved transitive dependency of Subprocess |

Direct versions are exact in Package.swift; Package.resolved records all revisions.
Tools Protocols declares a formatter-only main-branch dependency, but SwiftPM did not
include it in this resolved graph. No upstream code or manifest was patched.

Run the current Swift checks:

```bash
swift format lint --strict --recursive Package.swift Sources tests/SwiftLSPTests
swift build
swift test
swift build -c release
swift run swift-lsp --help
swift run swift-lsp --version
```

`tests/SwiftLSPTests/` is an explicit SwiftPM target alongside the Python M0 tests.
Its integration test sends a typed LSP request through Tools Protocols transport,
using Subprocess-owned pipes and an echo process, then verifies clean process exit.
This proves the library boundary, not semantic navigation against SourceKit-LSP.

Checks passed with Swift 6.4.2 / Xcode 27.2 on macOS 27.2. The release binary reports
arm64 and minimum OS 15.0, and its help/version commands run. Its inspected load
commands contain system library paths rather than build-machine toolchain paths.
GitHub Actions has now verified Swift 6.2.3 on macOS 15/26 and Swift 6.4.2 on
macOS 27, including real SourceKit navigation. See the recorded CI results below.
Swift 6.2.0 and Xcode 26.0.1 are not a verified build baseline.

The release CLI provides `definition`, `hover`, `symbols`, `status`, `stop`, and the
hidden `_worker` entrypoint, backed by automatic worker acquisition and concurrent
socket dispatch. Run `scripts/package-plugin.sh` to build, verify (`arm64`, `minos 15.0`),
and stage the release binary into `plugins/swift-lsp/bin/swift-lsp` (gitignored).
Signed packaging and clean-install harness smoke checks remain M3 work.

### Release contract foundation

`Sources/SwiftLSPCore/` owns pure, package-visible value types without importing
Foundation, Argument Parser, or LSP modules. The CLI target depends on this core.

- Public coordinates are one-based Unicode scalars. Conversion to/from zero-based
  UTF-16 rejects invalid columns, missing lines, and surrogate interiors. LF, CRLF,
  CR, empty documents, and end-of-line positions are covered by Swift tests.
- Success envelopes carry `schemaVersion: 1`, `coordinateBase: 1`,
  `positionEncoding: "unicode-scalar"`, an operation, coverage, and typed `data`.
  Coverage is explicitly complete, incomplete, or truncated.
- Failure envelopes carry an operation and `error` with machine code and message,
  without a success payload. Exit mappings are invalid input 2, unavailable session 3,
  server failure 4, unsupported feature 5, and cancellation 130; success is 0.
- Logical session identity contains canonical workspace and harness. Canonicalization
  occurs at the future I/O boundary; compatibility with a toolchain/worker version is
  a separate check before reuse. The identity type does not start a process.

The Swift suite now has 106 tests, including real SourceKit-LSP navigation, worker
acquisition, concurrent socket dispatch, and CLI contract coverage. Generated SwiftPM
workspace/user state and staged plugin binaries (`plugins/swift-lsp/bin/`) are ignored
rather than committed.

## M0 reproduction

The experimental runtime is Python with standard-library dependencies only. There is
no compiled Swift intermediary, MCP server, or persistent background service.

## Layout

- `plugins/swift-lsp/`: shared plugin package; root Antigravity manifest (`0.1.0`) and
  Codex overlay (`0.1.0`), with `bin/swift-lsp` populated by `scripts/package-plugin.sh`.
- `plugins/swift-lsp/skills/swift-definition/`: skill instructions for the bundled
  `swift-lsp` binary, plus `scripts/definition.py` retained for M0 test evidence.
  Installs copy this package without repository links.
- `.agents/plugins/marketplace.json`: local Codex marketplace catalog.
- `fixtures/navigation/`: a small SwiftPM workspace for manual harness trials.
- `tests/`: real-server navigation and deterministic protocol tests.

## Checks

Syntax checking without cache files:

```bash
python3 -B -c 'from pathlib import Path; [compile(p.read_text(), str(p), "exec") for p in Path(".").rglob("*.py") if ".build" not in p.parts]'
```

All tests, including the real SourceKit-LSP integration cases:

```bash
python3 -B -m unittest discover -s tests -v
```

Protocol tests alone:

```bash
python3 -B -m unittest discover -s tests -p test_session.py -v
```

Validate the plugin package:

```bash
agy plugin validate plugins/swift-lsp
```

The tests create temporary workspaces and check clean server exit. They need Xcode's
SourceKit system services and SwiftPM caches; Seatbelt can deny these even when the
fixture is writable. Report that environmental failure. Real-server verification in
this project has used normally approved execution outside Seatbelt. Never change
sandbox settings or disable approvals to make a test pass.

The skill-creator validator could not run under the system Python because PyYAML is
not installed. No dependency was added just for that check. Native plugin validation,
installation, and model-driven skill loading were tested instead. There is no external Python lint configuration; syntax and tests are the current
M0 checks. The Swift CI workflow does not run or install the Python prototype.

## Manual navigation

```bash
python3 -B plugins/swift-lsp/skills/swift-definition/scripts/definition.py \
  --workspace /path/to/package --file /path/to/package/Sources/Target/File.swift \
  --line 10 --column 5 --operation definition
```

Use `--operation hover` for type/documentation content and `--operation symbols` for
file symbols. Symbols requires no position. `--operation status` reports the resolved
executable and negotiated capabilities without `--file`. `--server-path` overrides the executable;
by default the script launches `xcrun sourcekit-lsp` from the selected toolchain.

Inputs are one-based lines and Unicode-scalar columns. Schema version 1 returns raw
LSP results in `results`, zero-based UTF-16 output positions, initialization/query
durations, and server exit status. Each invocation issues two queries to measure reuse
within the session; separate commands use separate processes. This repeated-query
interface is experimental, not a release contract.

Errors are JSON on stdout; usage errors exit 2, other handled failures exit 1.
Captured server logs go to stderr on error, capped at 64 KiB with truncation disclosed.
Requests have a 30-second response deadline and send cancellation on expiry; shutdown
has a five-second wait and cleanup terminates the owned process group. Source changes
before a query fail explicitly rather than silently mixing document snapshots.

## Plugin installation and smoke checks

These commands intentionally install into the invoking user's profile:

```bash
codex plugin marketplace add "$PWD"
codex plugin add swift-lsp@swift-lsp-local
agy plugin install "$PWD/plugins/swift-lsp"
```

Use a disposable copy of `fixtures/navigation`, start a fresh harness session there,
and invoke `$swift-definition` in Codex or `/swift-definition` in Antigravity. Ask for
all three operations on `Sources/Fixture/Greeting.swift`, line 3, column 15. The
expected definition is line 1, column 6; hover describes `greeting() -> String`, and
symbols includes the function and `message`. These expected values belong in the
verification, not in the agent's prompt.

Inspect actual tool output for `server_exit_code: 0` and check the source is unchanged.
A successful harness turn alone is insufficient: some turns report success after a
tool permission denial. If a sandbox blocks SourceKit, request a narrowly scoped
rerun through normal approval. Headless sessions may refuse that request.

M0 Codex trials used an isolated temporary `CODEX_HOME`; only its auth-file reference
pointed to the existing login. Antigravity's trial install was temporary. Cleanup must
remove the auth reference, uninstall the experimental plugin, and remove disposable
workspaces. Do not copy raw harness logs into public documentation: they contain local
paths and session identifiers.

## Current limits

The client is synchronous, saved-file-only, and SwiftPM-only. It advertises no dynamic
registration support and rejects unsolicited registrations. Source versions are local
to one invocation. Incremental editor buffers, cross-command reuse, indexed searches,
and production release hardening remain separate work. Stdin writes are nonblocking
with deadlines. Source reads and outgoing/incoming frames have an 8 MiB limit; JSON
escaping can cause a smaller source to exceed the outgoing frame budget. Oversize
inputs and responses fail explicitly rather than returning silently truncated results.

### Private session endpoints

`Sources/SwiftLSP/SessionEndpoint.swift` derives a stable socket basename from the
canonical workspace and harness. It checks the platform Unix socket path limit and
creates or validates a current-user-owned directory with mode 0700. Existing public
directories and final-component symlinks are rejected without changing permissions.
The caller must supply a directory under a trusted parent; runtime directory selection
and socket binding are not implemented yet. Future workers must verify the full
session identity during the handshake, independently of the shortened address hash.

`SessionAcquisition.swift` serializes startup work with a nonblocking `flock` on a
separate mode-0600 file. Contention is an explicit error; the caller will decide how
to retry once startup dispatch exists. Descriptors close on both success and thrown
startup errors, releasing ownership. Lock files stay in place to avoid splitting
contenders across different inodes. Symlinks, hard links, non-regular files, and public
permissions are rejected. Tests exercise separate open descriptors, successful reuse,
error cleanup, and independent harness acquisition; worker-process startup/crash tests
remain pending. This component does not yet launch SourceKit-LSP or bind a socket.

## GitHub Actions

`build.yml` runs on main pushes, pull requests, and manual dispatch. Matrix jobs do
not fail fast: each OS reports its own result. All runners are Apple Silicon.

| Runtime | Runner | Selected Xcode | Expected Swift series |
| --- | --- | --- | --- |
| macOS 15 | `macos-15` | 26.2 | 6.2 |
| macOS 26 | `macos-26` | 26.2 | 6.2 |
| macOS 27 | `xcode-27` | 27.2 | 6.4 |

Runner labels and installed Xcodes were checked against the official
[image inventory](https://github.com/actions/runner-images). Jobs verify actual OS,
architecture, and compiler series instead of trusting the label. Image changes that
remove a selected Xcode fail explicitly. The actionlint configuration recognizes the
new hosted `xcode-27` label, absent from actionlint 1.7.12's built-in list.

`bash scripts/ci/check.sh 27 6.4` runs the same lint, debug build, Swift tests, release
build, binary inspection, and help/version checks locally on the development machine.
It preserves the resolved dependency graph and retains per-check logs. Actions uploads
logs and unsigned release binaries for 14 days. A second matrix downloads the macOS 27
artifact and runs that identical binary on all three OS versions. These smoke checks
prove help/version startup; installed binary navigation and harness coverage remain
pending. The Swift suite also exercises real SourceKit navigation internally. CI jobs have bounded timeouts and read-only repository permissions.

`LSPRequests.swift` owns typed request continuations, deadlines, and cancellation in
one actor. Peer tests use request/notification streams for synchronization; immediate
expiry uses a zero deadline instead of sleeps or timing thresholds. Unanswered calls
are bounded even after cancellation. A caller cannot close the shared connection to
cancel its request; worker recovery policy remains separate.

The first remote macOS 15 lane failed while compiling Subprocess 1.0.2 with
Xcode 26.0.1: `Span.bytes` was diagnosed as requiring macOS 26. The same dependency
and macOS 15 deployment target built successfully in the Xcode 26.2 lane. The macOS
15 build lane therefore also selects Xcode 26.2, retaining the Swift 6.2 series and
the macOS 15 runtime target. The revised lane passed. No dependency fork or lowered
OS support requirement was introduced. The tested build baseline is Xcode 26.2 with
Swift 6.2.3; the tools-version declaration does not prove earlier patch compatibility.

`SourceKitIntegrationTests.swift` creates an isolated SwiftPM workspace, launches the
selected Xcode's SourceKit-LSP with Subprocess, initializes a typed Tools Protocols
connection, opens the source, and resolves a call twice through `LSPRequests`. It checks
the declaration position, physical file identity, unchanged source, and exit code zero
after shutdown/exit. The child operation has a 60-second outer deadline in addition
to individual request deadlines. Missing or denied SourceKit services fail visibly.
This test runs with `swift test` in every build lane; no harness installation is involved.

### Verified CI results

[Run 46312097858](https://github.com/edudar/swift-lsp/actions/runs/46312097858) on commit `c140943` passed all six jobs:

| Runtime | Xcode | Swift | Result |
| --- | --- | --- | --- |
| macOS 15.8.2 | 26.2 | 6.2.3 | Lint, builds, 42 tests, release checks passed |
| macOS 26.7.2 | 26.2 | 6.2.3 | Lint, builds, 42 tests, release checks passed |
| macOS 27.0.1 | 27.2 | 6.4.2 | Lint, builds, 42 tests, release checks passed |

Each test suite included the real SourceKit definition round trip. The same unsigned
macOS 27 release artifact also passed help/version execution on all three runtimes.
This verifies the listed OS/toolchain combinations and startup across the support
matrix; installed navigation commands, signing, and harness distribution remain M1 work.

`SwiftLSPCore/SessionHandshake.swift` defines the versioned reuse handshake. Its wire
fixture checks all identity and compatibility fields, including future protocol-version
rejection. The OS boundary must resolve paths and actual selected toolchain metadata
before constructing a handshake; the pure core does not inspect the environment.

`SourceKitToolchain.resolve()` runs on the concurrent executor and captures the
selected developer directory, canonical server executable, and SHA-256 fingerprint
of metadata plus server bytes. It uses Subprocess for selection/version commands.
The real toolchain test runs in each CI lane; temporary fingerprint fixtures verify
updates without changing the installed Xcode or user preferences.

`SourceKitProcess.swift` owns the real server process and its connection. Cooperative
caller operations run inside `withSession`; the session is valid only in that scope.
The process uses its own session/process group, and cancellation tears down that group
without targeting the caller. A shutdown event arms a bounded exit wait, so a server
that ignores `exit` cannot keep the process scope open indefinitely. Real-process tests
cover normal navigation/exit and reaping after operation errors or cancellation.

CI now exposes environment verification, lint, debug build, tests, release build,
and release inspection as separate steps with individual timeouts. The local script
still runs all phases by default; an optional third argument selects one phase. This
keeps logs and exit behavior consistent while identifying the phase of a slow or
stalled remote job. No test or OS lane is skipped.

`SocketChannel.swift` implements the bounded private frame stream independently of
SourceKit's LSP framing. `withSocketIO` owns a cancellable Dispatch I/O scope. A channel
permits one reader and one writer; errors invalidate its framing and end the connection.
No Unix endpoint is bound by this component yet.

`SessionSockets.swift` binds and connects private Unix endpoints using the framed
channel. Callback lifetimes own descriptors and inode-checked listener cleanup. Tests
use short isolated runtime directories, real sockets, and full handshake payloads.
Existing paths are not removed to make binding succeed; stale endpoint recovery still
belongs to the future acquisition/worker owner.

`WorkspaceWorker.swift` composes the owned SourceKit lifetime and private listener.
`WorkerProtocol.swift` defines control requests, status snapshots, and explicit
rejections. Tests run a real SourceKit child behind multiple socket connections and
verify that stop/expiry remove the endpoint and reap the server. The control plane is
serial; parallel navigation dispatch and automatic process acquisition are not wired.

`WorkerCommand.swift` provides the hidden process entry point; it is not a plugin-facing
manual session workflow. `ClientExecutable.swift` identifies the loaded executable
using its Mach-O UUID. The executable test finds the sibling build product through its
actual test bundle, exercising both SwiftPM build backends without hard-coded paths.
