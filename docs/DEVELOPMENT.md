# Development

These instructions reproduce the M0 prototype. They do not define the release build,
dependencies, support policy, or CLI contract. M1 will establish those explicitly
for the selected Swift release implementation.

## M1 baseline

The release build baseline is Swift 6.2; development is on macOS 27. Distribution
targets Apple silicon and macOS 15, 26, and 27, with a macOS 15 deployment target.
Release checks must cover all three OS versions. Compiler requirements and compatible
installed SourceKit-LSP versions are separate parts of the support contract.

The approved library evaluation candidates are swift-argument-parser,
swift-tools-protocols, and swift-subprocess. Exact versions and products are not yet
selected. The commands below still reproduce M0, not the future Swift build.

## M0 reproduction

The experimental runtime is Python with standard-library dependencies only. There is
no compiled Swift intermediary, MCP server, or persistent background service.

## Layout

- `plugins/swift-lsp/`: shared plugin package; root Antigravity manifest and Codex overlay.
- `plugins/swift-lsp/skills/swift-definition/`: skill instructions and the canonical
  `scripts/definition.py` client. Installs copy this package without repository links.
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
installation, and model-driven skill loading were tested instead. There is no CI or
external Python lint configuration yet; syntax and tests are the current checks.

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
