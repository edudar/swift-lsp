# Swift LSP

Status: M0 complete. M1 release design pending; release implementation has not started.

## 1. Purpose

Give Codex CLI and Antigravity CLI compiler-backed Swift navigation through plugins
that the project owns. Use Apple's SourceKit-LSP as the semantic engine. Keep Xcode
MCP available for project builds, tests, previews, debugging, and device operations.

This is an independent developer tool. Consumer projects must not acquire runtime
dependencies on it or need source changes to use it.

## 2. Proposed decisions

M0 established feasibility, not a release architecture. The proposals below guide
release design; runtime and distribution need an explicit decision before M1 code.

| ID | Proposal | Reason |
| --- | --- | --- |
| D1 | One client implementation shared by both plugins; release language undecided. | Avoid duplicate protocol and workspace logic. |
| D2 | Start with local macOS development using the selected Xcode toolchain. | Establish a working support baseline before promising other platforms. |
| D3 | Use CLI-backed skills initially; defer MCP unless workflow evidence calls for it. | Choose the interface using real harness behaviour. |
| D4 | First release exposes read-only navigation. | Bound scope and establish trustworthy results before adding edits. |
| D5 | First supported build context is a SwiftPM package root. | Avoid coupling the first release to Xcode build-setting discovery. |
| D6 | Select release session ownership using real workspace requirements and measurements. | The prototype lifecycle is evidence, not an inherited release contract. |
| D7 | Separate readiness failures from successful empty results. | Avoid reporting incomplete searches as evidence of no references. |
| D8 | Add no external dependencies until their need and scope are reviewed. | Keep dependencies inspectable without prematurely committing to custom protocol code. |

Codex and Antigravity plugin manifests do not currently document Claude Code's
`lspServers` integration. A plugin therefore needs executable runtime support: a
CLI invoked through a skill, or tools exposed by a bundled MCP server. A plugin
manifest alone cannot supply native harness LSP support.

## 3. Shape

```text
Codex plugin --------+
                    +--> shared client runtime --> SourceKit-LSP --> workspace
Antigravity plugin -+
```

Plugin packaging supplies installation, discovery, and usage guidance. The client runtime
owns JSON-RPC transport, LSP lifecycle, document versions, capabilities, and result
normalization. Keep that logic independent of the CLI or optional MCP entry point.
Choose release runtime and packaging at the start of M1; add module boundaries only
when current code needs them.

Session reuse must not imply that both harnesses share one mutable server process.
Prefer independently owned sessions initially; cross-harness sharing is deferred.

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

No release runtime, distribution contract, or supported version matrix has been
selected. M1 release implementation has not started. Existing tests and fixtures can
inform release acceptance tests; prototype code is reused only after an explicit
architecture decision. M2 indexed navigation has not started.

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
