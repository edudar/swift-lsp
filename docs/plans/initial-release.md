# Initial release: semantic Swift navigation

Status: initial direction accepted; M0 not started.

## Context and outcome

Codex CLI and Antigravity CLI need a reliable way to ask SourceKit-LSP about Swift
symbols. Claude Code's language-server plugin is a useful experience reference, but
its native LSP client is part of Claude Code. Our plugins must supply their own client
runtime through the extension mechanisms the target harnesses actually support.

The first release lets either harness inspect types, resolve definitions, list file
symbols, and find indexed references, implementations, and workspace symbols in a
SwiftPM fixture package. No consumer source or project configuration is changed.

The starting direction is recorded in [PLAN.md](../PLAN.md). The first experiment settles the
interface and process model before broad implementation.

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
improves the result. Both options retain the same LSP implementation. Implementation language is also an
M0 decision; the experiment may use a script without a compiled Swift intermediary. A long-lived
CLI service, if needed, requires its own lifecycle design before implementation.

## M1: reliable document navigation (P1)

Expose hover, definition, and document symbols through the chosen interface.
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

Acceptance: deterministic protocol tests and real-server tests resolve overloaded and
same-named symbols correctly, preserve Unicode positions, and handle invalid inputs,
server failure, and cancellation without corrupting later requests.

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

## M3: package both integrations (P1)

- Package the same executable for Codex and Antigravity with their respective manifests.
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
| 2 | Runtime and protocol foundation | Language-neutral spike; deterministic transport tests. |
| 3 | Definition vertical slice and M0 experiment | Real lookup from both harnesses; interface decision. |
| 4 | Lifecycle, synchronization, and document queries | M1 failure cases and real-server navigation. |
| 5 | Index readiness and cross-target queries | M2 acceptance checks. |
| 6 | Plugin packaging, documentation, and release checks | Clean-install smoke checks in both harnesses. |

Stop after each logical change for review unless the maintainer authorizes a batch.
Commit and push only when explicitly requested.

## Open decisions for review

- Is CLI-first with an evidence-based MCP fallback the desired M0 direction?
- Is a read-only SwiftPM first release sufficient before standalone Xcode projects?
- Which toolchain and harness versions should the first release promise to support?
- After M0, choose cold invocations versus persistent sessions and review dependency
  proposals against the demonstrated requirements.
