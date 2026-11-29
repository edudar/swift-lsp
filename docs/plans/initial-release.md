# Initial release: semantic Swift navigation

Status: M0 complete. M1 in progress; package/dependency foundation implemented, uncommitted.

## Context and outcome

Codex CLI and Antigravity CLI need a reliable way to ask SourceKit-LSP about Swift
symbols. Claude Code's language-server plugin is a useful experience reference, but
its native LSP client is part of Claude Code. Our plugins must supply their own client
runtime through the extension mechanisms the target harnesses actually support.

The first release lets either harness inspect types, resolve definitions, list file
symbols, and find indexed references, implementations, and workspace symbols in a
SwiftPM fixture package. No consumer source or project configuration is changed.

The starting direction is recorded in [PLAN.md](../PLAN.md). M0 establishes feasibility.
M1 selects and implements the release architecture; prototype conveniences do not
become release decisions by default.

## M0: prove the integration path (P1)

1. Record installed Codex, Antigravity, Swift, and SourceKit-LSP versions. Verify plugin
   manifests, skill/script invocation, and any relevant lifecycle hooks against them.
2. Build the smallest vertical slice: initialize SourceKit-LSP, open a fixture document,
   resolve a definition, and shut down. Follow interface-first and failing-test-first
   development; the spike must have an explicit cleanup path.
3. Invoke the lookup from each harness through a local plugin. Compare a CLI command
   with a minimal bundled MCP tool if needed to establish the actual tradeoff.
4. Measure initialization, first lookup, repeat lookup, and process cleanup. Assess
   whether a new process per command is practical or session reuse is required.
5. Record the chosen interface, session owner, dependency needs, and supported baseline.
   Review any external dependency before adding it.

Acceptance: both harnesses make a real lookup, return the expected fixture location,
and leave no child processes behind. Discovery and invocation must be demonstrated,
not inferred from a valid plugin manifest.

Decision gate: prefer CLI plus skill guidance if it is reliable and usable. Choose a
bundled MCP interface if structured tool discovery or process ownership materially
improves the result. Both options retain the same LSP implementation. Implementation
language was an experiment choice, not a release decision. The prototype uses a
script without a compiled Swift intermediary. A long-lived CLI service, if needed, requires its own lifecycle
design before implementation.

### M0 results and decisions

- Codex CLI 0.172.0 installed the package from the local marketplace into an isolated
  temporary profile, loaded the skill, invoked its helper, and resolved the fixture.
- Antigravity installed the package from a local directory, loaded the skill, invoked
  its helper, and resolved the fixture. The initial inventory reported 1.2.13; the
  final installed version is 1.5.20. Both were observed during this workstream.
- Xcode 27.2 (27B52), Apple Swift 6.4.2, arm64 macOS 27.2, and Python 3.9.6 formed
  the tested runtime baseline. Other versions are not yet a support promise.
- Both definition lookups returned line 1, UTF-16 character 5 (readable column 6),
  twice in one session, with server exit code 0. Both fixture sources were unchanged.
- Both harnesses initially encountered SourceKit service denials under Seatbelt.
  Normal approval-path reruns succeeded. No sandbox configuration was changed.
- Earlier attempts hit account quotas. Retrying later allowed the actual trials;
  quota failures were not counted as successful checks.

Five sequential fresh-server invocations of the same temporary fixture measured:

| Measurement | Median seconds |
| --- | --- |
| Initialize | 0.5874 |
| First definition query | 0.0818 |
| Repeated query in that session | 0.0091 |

These are tiny-fixture measurements with potentially warm filesystem/package caches,
not large-project latency claims. Harness reasoning and permission time are excluded.

Feasibility conclusions: installed skills can invoke a shared SourceKit-LSP client;
a compiled Swift intermediary and MCP layer are not required to prove that workflow.
Python and one server per command were prototype choices. These trials did not
compare release languages, distribution models, or large-project session strategies.
Permission friction is a release concern, particularly for unattended CLI use.

M0 acceptance is satisfied for definition lookup in both harnesses. Later prototype
extensions and their verification are recorded below as evidence, not M1 delivery.

## M1: release foundation and document navigation (P1)

This milestone is release implementation, not another proof of concept. The following
direction is approved; compatibility checks and detailed contracts are implementation
work, not another round of design approval:

- Distribution: bundle the same arm64 executable with each plugin. Define installation,
  updates, removal, signing requirements, and offline use; no first-run compilation.
- Runtime: implement the release client in Swift, as selected by the maintainer.
  Review protocol-library options and subprocess handling against the distribution,
  maintainability, and testability requirements. The approved evaluation candidates
  are swift-argument-parser, swift-tools-protocols, and swift-subprocess, now selected
  as the dependency combination. Review released
  versions, transitive dependencies, and API integration before selecting pins.
- Support: Swift 6.2 build baseline; development on macOS 27; Apple silicon binaries
  with a macOS 15 deployment target and validation on macOS 15, 26, and 27. Select
  compatible harness and Xcode/SourceKit-LSP versions for that runtime matrix.
- Interface: specify command names, position semantics, output/error schema, exit
  statuses, cancellation, and capability/status reporting. The prototype's repeated
  benchmark queries are not the user-facing release command contract.
- Session ownership: reuse is scoped to project/workspace and isolated by harness.
  Files are documents within a session, and task boundaries do not end it. Implement
  automatic acquisition, idle expiry, crash recovery, and update behaviour using
  PLAN.md; Codex and Antigravity must retain separate language-server sessions.
- Verification: establish build/lint/test commands and CI for the chosen runtime now,
  including installed-artifact tests and both harness smoke checks.

Swift, platform support, dependency families, bundled binaries, reusable sessions, and
CLI direction are settled in PLAN.md D1, D2, D6, D8, D9, and D10. The lifecycle
and command-contract direction is also approved. Record tested dependency versions
and compatibility results as implementation proceeds.
Evaluate existing prototype code against them; keep useful fixtures and behavioural
acceptance cases without treating the prototype implementation as the default.

Deliver installable plugin packages with hover, definition, and document symbols.
Illustrative CLI shape, not a frozen command contract:

```text
swift-lsp hover --workspace <package-root> --file <path> --line <n> --column <n>
swift-lsp definition --workspace <package-root> --file <path> --line <n> --column <n>
swift-lsp symbols --workspace <package-root> --file <path>
```

- Discover SourceKit-LSP through the active toolchain and allow an explicit executable
  override. Report the actual executable and capabilities in a status/doctor operation.
- Validate workspace roots, file paths, and positions before sending requests. Define
  symlink handling and generated-document access; reject ordinary source paths outside
  the selected workspace.
- Propose one-based line and Unicode-scalar column inputs for the CLI. Convert to the
  server's negotiated position encoding and test non-ASCII and non-BMP characters.
  MCP, if chosen, must document equally explicit position semantics.
- Synchronize current file contents before each query, with monotonic document versions.
  Support saved files initially; editor buffers are deferred. Results describe the
  synchronized snapshot, not necessarily a concurrently changing file on disk.
- Handle fragmented and combined LSP frames, request IDs, notifications, server requests,
  capability changes, cancellation, deadlines, malformed messages, and subprocess exit.
- Keep machine-readable output on stdout and diagnostic logs on stderr. Define a
  versioned result envelope, stable error categories, and explicit truncation metadata.
- Permit only read operations. Refuse server requests to apply edits; report an explicit
  unsupported response for unimplemented server requests. Document expected cache and
  build-artifact writes separately from source mutations.

Acceptance: the chosen release artifact installs cleanly and performs the operations
through both harnesses on the declared baseline. Deterministic protocol tests and
real-server tests resolve overloaded and
same-named symbols correctly, preserve Unicode positions, and handle invalid inputs,
server failure, and cancellation without corrupting later requests.

### M1 foundation progress

- Root Swift 6.2 package with a macOS 15 deployment target and a help/version CLI.
- Exact direct pins: Argument Parser 1.8.2, Tools Protocols 0.0.10, Subprocess 1.0.2;
  the resolved transitive package is Swift System 1.9.0.
- The typed request/reply test confirms Tools Protocols transport can communicate
  through Subprocess pipes and exit cleanly. No custom framing adapter was needed.
- Strict Swift formatting, debug build, one Swift Testing test, and release build pass.
  All 22 Python M0 tests still pass independently.
- Release help/version smoke checks pass; binary metadata reports arm64 and minimum
  macOS 15.0. These are not execution tests on macOS 15 or 26.
- The installed compiler is Swift 6.4.2. Swift 6.2 execution, older-OS checks, CI,
  production navigation, sessions, and final plugin packaging remain unverified or
  unimplemented.
- The next contract slice now defines a framework-independent core for coordinates,
  outer result/error envelopes, exit mappings, and workspace/harness identity. Stubs
  failed before implementation; the Swift suite now passes 17 tests. CLI operation
  dispatch and socket/session workers are not implemented. Next: wire the command
  boundary and session acquisition to these reviewed contracts.

### Prototype verification carried forward from M0

Version 0.0.5 is the recorded M0 prototype snapshot, not an M1 release artifact. The verification layers differ:

| Check | Result |
| --- | --- |
| Real-server and deterministic protocol suite | 22 tests passed after final code changes. |
| Codex model-driven plugin trial | Definition, hover, and symbols passed on 0.0.3. |
| Antigravity model-driven plugin trial | Definition and hover passed on 0.0.2; symbols hit a permission denial. |
| Final Antigravity model-driven retry | Blocked by account quota before any tool invocation. |
| Final installed 0.0.5 script in both package locations | Navigation and status checks passed; installed bytes matched source. |
| Native Antigravity package validation | Passed; optional logo absent. |
| Skill-creator validator | Not run successfully: system Python lacks PyYAML. |

Direct installed-script checks are not substitutes for model-driven harness checks.
Codex and Antigravity discovered the skill and invoked its actual packaged runtime;
final runtime changes then received the direct checks and test suite above. A later
successful harness verification is still needed for the final snapshot.

The tests cover Unicode conversion, overload resolution, empty files, malformed and
fragmented frames, coalesced responses, request deadlines under notifications,
cancellation, edit rejection, unsolicited registration rejection, bounded stderr,
blocked stdin, explicit server exit, source-change refusal, and process cleanup.
No wall-clock sleep or performance pass/fail threshold is used.

Cleanup removed the temporary Antigravity plugin, isolated Codex profile and auth-file
reference, and both disposable harness workspaces. Other installed plugins were left
alone. Both fixture sources were checked unchanged before removal.

Prototype follow-up and release inputs:

- Preserve the failed, denied, and quota-blocked cases as operational evidence.
- Verify interruption cleanup and adversarial peer behaviour in the release client.
- Translate useful acceptance cases to the chosen release implementation; the Python
  test count is not evidence that the release client is complete.
- Keep prototype and release work distinguishable in the review and commit sequence.
  M0 is committed separately from future release implementation.

## M2: indexed navigation (P1)

Add references, implementations, and workspace symbol search.

- Negotiate advertised capabilities; unsupported operations return a specific error.
- Treat initialization, document analysis, dependency preparation, and index freshness
  as separate concerns. Avoid fixed sleeps as a substitute for readiness.
- Use available indexing/progress signals and record their limits. If completeness
  cannot be established, say so; do not label an empty result as a complete search.
- Explain when a package build is required. Define and disclose whether the tool can
  trigger builds or background preparation before enabling either by default.
- Bound result counts, open documents, outstanding requests, frame sizes, and logs.
  Pick concrete limits from fixture measurements and document truncation and errors.

Acceptance: references and implementations cross fixture target boundaries; a cold
workspace, unavailable dependency, stale index, unsupported feature, and empty result
each produce distinguishable outcomes where the server supplies enough evidence.

## M3: release qualification of both integrations (P1)

- Qualify the release artifact already packaged for both harnesses in M1.
  Pin and document the harness versions actually tested.
- Include concise skills explaining when to query symbols and how to interpret errors,
  readiness, and truncated results. Describe limitations relative to native LSP support.
- Resolve executable and workspace paths without machine-specific locations. Define
  installation, updates, removal, and persistent-state ownership.
- Recheck source snapshots between requests and test external file changes, including
  edits from another harness. Do not share mutable sessions across harnesses initially.
- Document build, lint, unit, real-server, and harness smoke checks in DEVELOPMENT.md.
  Define CI and minimum platform/toolchain versions from the validated baseline.

Acceptance: clean installation of each plugin completes hover, definition, symbols,
and reference queries on the fixture. Shutdown/removal leaves no orphaned processes,
and consumer source files remain unchanged.

## Verification strategy

- Protocol tests use a controllable fake peer for framing, out-of-order responses,
  cancellation, lifecycle transitions, and explicit server requests.
- Semantic tests use a small multi-target SwiftPM fixture with overloads, shadowing,
  conformances, cross-target references, and Unicode text.
- Integration tests launch the real selected SourceKit-LSP; unavailable system services
  are reported as environmental failures or explicit skips, never passes.
- Harness smoke checks prove installation, discovery, invocation, output interpretation,
  and cleanup in both CLIs. Validate schema/output and expected symbol locations.
- Keep fixtures isolated, log versions, and terminate children on success and failure.
  Use signals and protocol events instead of timing sleeps.

## Commit sequence

Each row is a group of small, independently reviewable commits, not one large commit.
Keep each commit within AGENTS.md limits; do not commit interface stubs or failing tests.

| Order | Group | Required evidence |
| --- | --- | --- |
| 1 | Planning documents | Review of scope and M0 gate. |
| 2 | M0 feasibility evidence | Prototype, fixture, plugin trials, and measured findings. |
| 3 | M1 release architecture | Reviewed runtime, distribution, support, and command contracts. |
| 4 | Release runtime and navigation | Build/CI, installed packages, protocol tests, and both harness checks. |
| 5 | Index readiness and cross-target queries | M2 acceptance checks. |
| 6 | Plugin packaging, documentation, and release checks | Clean-install smoke checks in both harnesses. |

Stop after each logical change for review unless the maintainer authorizes a batch.
Commit and push only when explicitly requested.

## M1 implementation sequence

1. Establish the Swift package and build/lint/test workflow. Resolve compatible released
   versions of Argument Parser, Tools Protocols, and Subprocess; verify their APIs fit
   together and the package builds with a macOS 15 deployment target. Record exact
   pins and transitive dependencies. Confirm Swift 6.2 compatibility independently of
   the newer local compiler before claiming that baseline is tested.
2. Define the command and versioned result/error types, then write failing contract
   tests. Implement subcommands, explicit position conversion, exit codes, cancellation,
   and status reporting against the reviewed signatures.
3. Implement automatically acquired workspace/harness sessions over private local
   communication. Test concurrent starts, document synchronization, independent request
   cancellation, idle expiry, interruption, crashes, and incompatible client/toolchain
   replacement. Keep the owner and cleanup boundaries explicit.
4. Implement definitions, hover, and document symbols against real SourceKit-LSP.
   Carry forward behavioural fixture cases, not an assumption of Python code parity.
5. Build the installed arm64 artifact, bundle it with both plugins, and run installed
   binary and model-driven smoke checks. Establish the macOS 15/26/27 matrix and record
   the actual harness and Xcode/server versions tested. Do not claim unrun checks.

Each step is split into independently verified changes under AGENTS.md commit limits.
Package version selection, OS/server compatibility, CI, signing, installation, and
updates are work inside M1. They do not require reopening settled design decisions.
If a check invalidates a requirement or forces a material behaviour change, present
that concrete finding for review.

The initial release remains read-only and SwiftPM-focused. Xcode project support and
other deferred scope do not block starting M1.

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
