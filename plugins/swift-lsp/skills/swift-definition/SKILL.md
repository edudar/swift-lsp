---
name: swift-definition
description: Inspect definitions, type information, or file symbols in saved SwiftPM source files using SourceKit-LSP.
---

Run the bundled `swift-lsp` binary, resolving its path relative to this skill's
directory (`<skill-directory>/../../bin/swift-lsp`), not the workspace or plugin root:

```text
<skill-directory>/../../bin/swift-lsp definition --workspace <package-root> --harness <codex|antigravity> --file <source-path> --line <line> --column <column>
<skill-directory>/../../bin/swift-lsp hover --workspace <package-root> --harness <codex|antigravity> --file <source-path> --line <line> --column <column>
<skill-directory>/../../bin/swift-lsp symbols --workspace <package-root> --harness <codex|antigravity> --file <source-path>
<skill-directory>/../../bin/swift-lsp status --workspace <package-root> --harness <codex|antigravity>
<skill-directory>/../../bin/swift-lsp stop --workspace <package-root> --harness <codex|antigravity>
```

Pass `--harness codex` when invoked from Codex CLI or `--harness antigravity` when
invoked from Antigravity CLI so workspace sessions stay isolated per harness. Pass
`--format readable` for human-readable output; JSON is the default.

Both input and output coordinates use one-based lines and one-based Unicode-scalar
columns (`coordinateBase: 1`, `positionEncoding: "unicode-scalar"`). Success envelopes
carry `schemaVersion: 1`, `operation`, `coverage` (`complete`, `incomplete`, or
`truncated`), and typed `data`. Failure envelopes carry `schemaVersion: 1`, `operation`,
and `error` (`code`, `message`). Exit codes are `0` (success), `2` (invalid input),
`3` (session unavailable), `4` (server failure), `5` (unsupported feature), and `130`
(cancelled).

Use returned semantic locations as evidence. If the command fails or returns no
locations, report that outcome; do not substitute text search as a successful lookup.
SourceKit system services may be denied in a restricted sandbox. If services are denied,
request permission to rerun the exact command through the harness's normal approval
mechanism; do not change sandbox settings or bypass approvals. The binary reads saved
files only and must not edit source files.
