# Swift LSP

Status: M0 complete. M1 implementation complete (106 Swift tests, CLI + worker + plugin
packaging); M2 and M3 remaining.

## 1. Purpose

Give Codex CLI and Antigravity CLI compiler-backed Swift navigation through plugins
that the project owns. Use Apple's SourceKit-LSP as the semantic engine. Keep Xcode
MCP available for project builds, tests, previews, debugging, and device operations.

This is an independent developer tool. Consumer projects must not acquire runtime
dependencies on it or need source changes to use it.

## 2. Decisions and remaining proposals

M0 established feasibility, not a release architecture. The proposals below guide
release design. Swift, platform support, bundled binaries, the dependency families,
workspace sessions isolated by harness, automatic acquisition, lifecycle policy, and
CLI direction are approved. Exact library versions and the tested server/harness matrix
are implementation validation tasks, not additional design gates.

| ID | Proposal | Reason |
| --- | --- | --- |
| D1 | One Swift client implementation shared by both plugins. | Maintainer-selected release language; shared protocol and workspace logic. |
| D2 | Develop on this machine using a Swift 6.2 build baseline and macOS 27; distribute for macOS 15, 26, and 27 on Apple silicon. | Keep development requirements separate from supported runtime platforms. |
| D3 | Use CLI-backed skills initially; defer MCP unless workflow evidence calls for it. | Choose the interface using real harness behaviour. |
| D4 | First release exposes read-only navigation. | Bound scope and establish trustworthy results before adding edits. |
| D5 | First supported build context is a SwiftPM package root. | Avoid coupling the first release to Xcode build-setting discovery. |
| D6 | Scope reusable sessions to a project/workspace and isolate them by harness. | Codex and Antigravity accessing the same project must not share a language-server session. |
| D7 | Separate readiness failures from successful empty results. | Avoid reporting incomplete searches as evidence of no references. |
| D8 | Use Argument Parser, Tools Protocols, and Subprocess; evaluate and pin compatible released versions. | Maintainer-approved dependency combination; exact versions and integration remain to be verified. |
| D9 | Bundle the same versioned arm64 binary with each harness plugin. | Keep installation and updates aligned with each plugin; accept duplicate binaries. |
| D10 | Use conventional subcommands, JSON by default, a versioned result contract, and one requested operation per command. | Agent-facing CLI with optional readable output; benchmark repetition stays separate. |

Codex and Antigravity plugin manifests do not currently document Claude Code's
`lspServers` integration. A plugin therefore needs executable runtime support: a
CLI invoked through a skill, or tools exposed by a bundled MCP server. A plugin
manifest alone cannot supply native harness LSP support.

### Build and runtime support

- Implementation/build baseline: Swift 6.2, using Swift 6 strict concurrency. A newer
  installed compiler does not raise the declared minimum by itself.
- Development host: the maintainer's macOS 27 machine.
- Distribution: Apple silicon (`arm64`), deployment target macOS 15, with release
  validation on macOS 15, 26, and 27. Intel and other platforms are outside initial scope.
- Evaluate the approved libraries' released versions, transitive dependencies, API
  availability, and transport/subprocess integration before selecting package pins.
  The library families are approved; exact versions and linked products still need
  compatibility review.
- Build-toolchain requirements are separate from the user's installed SourceKit-LSP.
  Declare and test compatible Xcode/server versions on each supported OS. A binary
  built on macOS 27 must not depend on newer runtime APIs unavailable on macOS 15.

## 3. Shape

```text
Codex plugin ------> client session A --> SourceKit-LSP A --+
                                                          +--> workspace
Antigravity plugin -> client session B --> SourceKit-LSP B --+
```

Plugin packaging supplies installation, discovery, and usage guidance. The client runtime
owns JSON-RPC transport, LSP lifecycle, document versions, capabilities, and result
normalization. Keep that logic independent of the CLI or optional MCP entry point.
Define the Swift runtime dependencies and packaging at the start of M1; add module boundaries only
when current code needs them.

Both plugins use the same client implementation, with separate session state and
SourceKit-LSP processes. No mutable session is shared between harnesses.

### Workspace sessions and lifecycle

The selected ownership boundary is the canonical project/workspace plus harness
identity. Source files are documents within that session, not separate sessions.
Tasks can reuse the same workspace session; task completion does not define its end.

- Codex plus workspace A and Antigravity plus workspace A are distinct sessions.
- Different workspaces in one harness are distinct sessions.
- Bind each session to its selected toolchain and client version. Reuse requires
  compatibility; workspace equality alone must not attach to incompatible state.
- Source changes on disk remain visible to both harnesses. Each session independently
  synchronizes its documents before queries; session isolation is not file isolation.

Approved lifecycle:

- A query identifies workspace and harness, with the CLI finding or starting the
  matching session. This avoids making the model retain a session ID across tasks.
- Keep explicit inspection and idempotent stop commands for diagnostics and control.
- Expire idle sessions independently of the model or harness shutdown hooks. Use
  named, configurable limits; select defaults through tests and measurements. Do not
  expire a session underneath active work without a defined drain/cancellation path.
- Report crashed, expired, and incompatible sessions explicitly. Replace incompatible
  sessions explicitly, without silently reusing stale state.
- Use private local communication. Serialize document synchronization within a session;
  correlate requests and cancel them individually. One caller must not kill another
  caller's work. Test concurrent callers and shutdown races.

A private Unix-domain socket is the implementation direction for local communication;
no network listener is needed. Idle defaults, exact error cases, and restart mechanics
are implementation details to specify and test within the approved policy. Escalate
only if validation requires a material change to the agreed behaviour.

### CLI contract

Use definition, hover, symbols, and status subcommands, with JSON as the default and
optional readable output. Each invocation requests one operation. Use one-based
Unicode-scalar input coordinates and normalize output coordinates consistently with
explicit encoding metadata. LSP wire coordinates remain internal. Define versioned
result/error types, stable exit codes, explicit incomplete/truncated outcomes, and
stderr diagnostics before implementing the commands; cover the contract with tests.

### Source layout

| Target | Responsibility | Dependencies |
| --- | --- | --- |
| SwiftLSPCore | Coordinate semantics, outer result/error contracts, logical session identity | Swift standard library |
| SwiftLSP | CLI and the future process/session I/O boundary | Core, Argument Parser, Tools Protocols, Subprocess |
| SwiftLSPTests | Pure contract tests and transport/process integration | Core and CLI dependencies |

The core does not canonicalize filesystem paths or acquire sessions. These effects
belong at the outer boundary. Its types are package-visible, not a public library API.

## 4. Milestones

| Priority | Milestone | Usable outcome |
| --- | --- | --- |
| P1 | M0: integration experiment | One real definition lookup from each harness; interface and lifecycle choice recorded. |
| P1 | M1: release foundation and navigation | Installable release implementation of types, definitions, and file symbols, with explicit support and CLI contracts. |
| P1 | M2: indexed navigation | References, implementations, and workspace symbols have explicit readiness handling. |
| P1 | M3: release qualification | Qualify the already installable plugins end to end on the declared support baseline. |
| P2 | Later work | Hierarchies, diagnostics, Xcode project support, and reviewed edit proposals. |

See [the initial release plan](plans/initial-release.md) for behaviour, implementation
order, and acceptance checks. Priority labels rank work; they are not bug findings.

## 5. Deferred scope

- Standalone Xcode project support: establish compiler settings and index integration.
- Automatic diagnostics after edits: negotiate diagnostics and integrate harness hooks.
- Call and type hierarchies: extend indexed navigation after M2.
- Rename and code actions: return reviewable workspace edits before considering writes.
- Other languages, platforms, remote execution, and public library APIs.
- Background services shared across harnesses and unsolicited workspace watching.

## 6. As built

M0 proved installed skill invocation in Codex and Antigravity. Both resolved the
fixture call through SourceKit-LSP and reported clean server exit. Normal sandbox
execution denied SourceKit services; normally approved reruns succeeded.

The Python prototype was extended with hover, file symbols, status, and protocol
failure tests. Those extensions were incorrectly counted as M1 progress. They remain
M0 evidence: 22 tests passed and installed copies were checked directly, with the
recorded limits on model-driven Antigravity verification.

Swift is selected for the release client. The build baseline is Swift 6.2; runtime
support is macOS 15, 26, and 27 on Apple silicon. Each plugin bundles the binary.
Argument Parser, Tools Protocols, and Subprocess are selected, with version pins and
compatible harness/server versions still open. M1 has started with the root Swift
package, exact direct dependency pins, and a typed transport/subprocess integration
test. Debug/release builds pass on the local Swift 6.4.2 compiler; the declared Swift
6.2 series and older-OS runtime matrix are verified in CI with the versions below.
M1 now delivers the public `swift-lsp` CLI (`definition`, `hover`, `symbols`, `status`,
and `stop`), automatic worker acquisition, concurrent socket dispatch, and
`scripts/package-plugin.sh` to stage the verified arm64 binary into
`plugins/swift-lsp/bin/swift-lsp` for both Codex and Antigravity (`0.1.0`), with 106
Swift tests. Existing tests and fixtures can inform release acceptance tests; prototype
code is reused only after an explicit architecture decision. M2 indexed navigation and
M3 clean-install harness qualification have not started.

See [prototype reproduction](DEVELOPMENT.md) and the milestone plan for evidence,
release design gates, and remaining work.

## 7. References

- [SourceKit-LSP](https://github.com/swiftlang/sourcekit-lsp)
- [SourceKit-LSP extensions](https://github.com/swiftlang/sourcekit-lsp/blob/main/Contributor%20Documentation/LSP%20Extensions.md)
- [Claude Code's LSP integration](https://code.claude.com/docs/en/plugins/code-intelligence)
- [Codex plugin packaging](https://developers.openai.com/plugins/build/plugins)
- [Antigravity plugin authoring](https://antigravity.google/docs/build-plugins)

Recheck harness manifests and installed toolchain capabilities during M0. These
external interfaces can change independently of this project.

### Command argument boundary progress

Document arguments now parse workspace, harness, source path, and one-based position
into a typed request. Workspace paths must be absolute; source paths are resolved
relative to that workspace, standardized, and symlink-resolved before containment is
checked. Unknown harnesses, non-positive positions, and escaping paths are rejected.
This boundary does not yet verify file existence or execute a session request. It is
not registered as a working navigation subcommand until dispatch exists. Filesystem
canonicalization belongs on the future I/O boundary, not the pure core.

### Session endpoint progress

Stable workspace/harness socket addresses and private directory validation are
implemented, with eight tests covering address stability, workspace/harness isolation,
permissions, symlinks, invalid URLs, and Unix socket path limits. This is a filesystem
boundary component, not a running session. Directory selection, socket binding,
concurrent acquisition, worker identity/compatibility handshakes, and lifecycle handling
remain in M1. Callers must use a trusted parent and workers must compare full identities
before reuse. No plugin behaviour changes yet.

Startup work can now be serialized with a nonblocking, harness-scoped acquisition
lock. Seven further tests cover contention, release after success/failure, independent
harnesses, and unsafe lock files. Lock files retain their inode across acquisitions;
only the descriptor lifetime carries ownership. Automatic retries, startup handshakes,
and worker-process crash/cleanup tests remain pending.

### Supported-version CI

GitHub Actions now defines independent arm64 build/test jobs for macOS 15 with
Xcode 26.2, macOS 26 with Xcode 26.2, and macOS 27 with Xcode 27.2. The first two
check the Swift 6.2 series; the development lane checks 6.4. Each runs strict lint,
debug/release builds, Swift tests, binary metadata inspection, and help/version smoke
checks. A dependent runtime matrix runs the macOS 27 binary unchanged on all supported
OS versions. Logs and binaries are retained as artifacts. Remote results, rather than
workflow existence, establish compatibility; no remote pass is claimed before execution.

### Bounded request progress

An actor now owns typed requests on an existing Tools Protocols connection. Each
request has a deadline and independent task cancellation, with one terminal result
and late-reply handling. The default limit is 64 unanswered requests and the default
deadline is 30 seconds. Cancelled/timed-out requests retain capacity until the peer
replies or the connection closes, because the transport retains those callbacks;
capacity exhaustion rejects new work explicitly. Five deterministic peer tests cover
normal reuse, errors, cancellation isolation, immediate expiry, and bounded capacity.
Worker startup/recovery and real-server Swift coverage remain subsequent M1 work.

The first remote macOS 15 lane failed while compiling Subprocess 1.0.2 with
Xcode 26.0.1: `Span.bytes` was diagnosed as requiring macOS 26. The same dependency
and macOS 15 deployment target built successfully in the Xcode 26.2 lane. The macOS
15 build lane therefore also selects Xcode 26.2, retaining the Swift 6.2 series and
the macOS 15 runtime target. The revised lane passed. No dependency fork or lowered
OS support requirement was introduced. Xcode 26.2 / Swift 6.2.3 is the tested build
baseline; compatibility with earlier Swift 6.2 patch releases is not claimed.

### Real SourceKit request verification

The Swift suite now has 42 tests, including a real selected-toolchain SourceKit-LSP
process. An isolated SwiftPM fixture initializes, opens a document, resolves the same
call twice through the bounded request actor, and shuts down with exit code zero.
Declaration positions, physical file identity, source preservation, and temporary
workspace cleanup are checked. The full local CI script passes with this test included.
Navigation CLI dispatch, workspace workers, and installed harness checks remain pending.

The [six-job CI run](https://github.com/edudar/swift-lsp/actions/runs/46312097858) for `c140943`
passed: macOS 15.8.2 and 26.7.2 with Xcode 26.2 / Swift 6.2.3, and macOS 27.0.1 with
Xcode 27.2 / Swift 6.4.2. Each build lane passed 42 tests including real SourceKit
navigation. The macOS 27 release binary passed help/version execution on all three
runtimes. See DEVELOPMENT.md for the exact matrix and remaining release checks.

### Session compatibility contract

Session reuse now has a Codable handshake that compares the full canonical workspace
and harness identity, wire protocol version, exact client version, and SourceKit
identity (developer directory, executable path, and executable fingerprint). Each mismatch
is explicit; a matching address hash is insufficient. Paths and toolchain metadata
are resolved at the I/O boundary. This pure contract does not yet connect to or replace
a worker. Tests cover decoded wire messages and every compared field.

### Selected toolchain resolution

The I/O boundary resolves `xcode-select -p` and `xcrun --find sourcekit-lsp`, then
fingerprints the server bytes together with Xcode build and Swift compiler metadata.
The bundled server has no `--version` option, so reuse does not depend on one. Each
metadata command has a 30-second deadline and bounded output. Executable hashing uses
64 KiB reads outside coordinating actors. Tests cover stable fingerprints, binary and
metadata changes, missing files, and the actual selected Xcode installation.

### Owned SourceKit lifecycle

`SourceKitProcess.withSession` now owns the selected executable, isolated child
process group, initialization, UTF-16 negotiation, operation scope, shutdown, and
exit. Shutdown requests and exit waits each have a five-second deadline; cancellation
or failure tears down only the owned process group, with a graceful step followed by
a forced kill. Caller operations use an initialized session without connection-close
authority. The real navigation test now uses this production path; error/cancellation
tests verify that the child has been reaped. This is the inner server lifetime, not
yet the cross-command workspace worker or its Unix socket dispatch.

CI now exposes environment verification, lint, debug build, tests, release build,
and release inspection as separate steps with individual timeouts. The local script
still runs all phases by default; an optional third argument selects one phase. This
keeps logs and exit behavior consistent while identifying the phase of a slow or
stalled remote job. No test or OS lane is skipped.

A failed executable launch now returns its Subprocess error without constructing a
transport. A regression test exposed the transport's deinitialization assertion when
created before a spawn failure; connection creation now occurs only inside the
successful child scope. The operation callback is not entered on launch failure.

The cancellation test's startup-event stream now finishes on every task exit. A
missing-server regression previously hung because no started event could arrive; it
now closes the stream and exposes the original startup error. This changes test
synchronization, not server failure policy or required integration coverage.

### Private worker frames

Worker communication now has four-byte big-endian length prefixes and an 8 MiB
frame limit. Empty or oversize frames fail explicitly before body allocation. Raw
Unix socket I/O uses nonblocking descriptors, absolute per-frame deadlines, same-user
peer credentials, and SIGPIPE suppression. Cancellation is scoped to the calling
connection; blocking polls run on a Dispatch queue outside coordinating actors.
Real socket-pair tests cover framing, limits, EOF, broken peers, and cancellation.
Listener binding, full handshake exchange, and workspace worker dispatch follow.

The nonblocking writer now attempts a send before waiting for readiness. On macOS,
a peer read shutdown can suppress write readiness while the kernel still accepts a
write; waiting first incorrectly expired the deadline. A socket probe confirmed the
semantics. Tests now distinguish this half-close from a fully closed peer, which must
produce `EPIPE` without SIGPIPE.

### Bound workspace endpoints

Private endpoints now support scoped listeners and connections. Binding never
unlinks an existing path; socket files use mode 0600 in the checked 0700 directory.
Clients reject non-socket or foreign-owned endpoints, and both connected ends verify
the peer user. Cleanup checks device/inode/type before unlinking and leaves a replaced
path intact. Real endpoint tests exchange and validate the full compatibility handshake,
reject competing listeners, and verify cancellation cleanup. Workspace process
bootstrap, dispatch, and automatic acquisition remain the next M1 layer.

An owned SourceKit connection closing now interrupts the active operation scope.
A real-process regression kills the fixture's server after a completed typed round
trip and verifies explicit disconnection plus process reaping. User cancellation
retains cancellation semantics. This prevents a background worker from continuing
to wait or serve a stale initialized session after its server disappears.

### Persistent workspace service

A workspace worker now owns one initialized SourceKit process while serving multiple
private socket clients. Control messages support status and explicit stop, require the
full compatibility handshake, and reject malformed/incompatible clients without
ending the worker. Configured idle expiry applies between requests; no shipping idle
default is selected by this internal service. Stop acknowledges a stopping phase,
then the owned scope drains and reaps SourceKit. Real-process tests verify PID reuse,
rejection recovery, stop cleanup, and deterministic zero-idle expiry. Process bootstrap
and navigation command dispatch remain subsequent M1 changes.

### Worker executable entry point

A private `_worker` subcommand now runs the workspace service as a real executable
process. It validates paths/harness/idle bounds, reports one readiness snapshot, and
handles SIGINT/SIGTERM through scoped cancellation. Client compatibility identifies
the loaded Mach-O build UUID as well as the release version, so replacing a dev
binary on disk does not misidentify an already-running build. A cross-process test
starts the actual binary, reuses its SourceKit child across socket requests, and
verifies cleanup after both stop and SIGTERM. Automatic acquisition and public
navigation dispatch remain unwired.
