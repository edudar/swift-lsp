# Swift LSP

Status: initial direction accepted. M0 will settle interface, lifecycle, and language choices.

## 1. Purpose

Give Codex CLI and Antigravity CLI compiler-backed Swift navigation through plugins
that the project owns. Use Apple's SourceKit-LSP as the semantic engine. Keep Xcode
MCP available for project builds, tests, previews, debugging, and device operations.

This is an independent developer tool. Consumer projects must not acquire runtime
dependencies on it or need source changes to use it.

## 2. Proposed decisions

These decisions guide M0; choices explicitly assigned to the experiment remain open.

| ID | Proposal | Reason |
| --- | --- | --- |
| D1 | One LSP client implementation shared by both plugins; language chosen in M0. | Avoid duplicate protocol and workspace logic. |
| D2 | Start with local macOS development using the selected Xcode toolchain. | Establish a working support baseline before promising other platforms. |
| D3 | Prove navigation through a CLI first; compare CLI and MCP delivery in M0. | Choose the interface using real harness behaviour. |
| D4 | First release exposes read-only navigation. | Bound scope and establish trustworthy results before adding edits. |
| D5 | First supported build context is a SwiftPM package root. | Avoid coupling the first release to Xcode build-setting discovery. |
| D6 | Keep explicit session ownership and bounded process lifetime. | Reuse initialization without orphaning language servers. |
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
Choose packaging after M0; add module boundaries only when current code needs them.

Session reuse must not imply that both harnesses share one mutable server process.
Prefer independently owned sessions initially; cross-harness sharing is deferred.

## 4. Milestones

| Priority | Milestone | Usable outcome |
| --- | --- | --- |
| P1 | M0: integration experiment | One real definition lookup from each harness; interface and lifecycle choice recorded. |
| P1 | M1: reliable navigation | Types, definitions, and file symbols resolve through the chosen interface. |
| P1 | M2: indexed navigation | References, implementations, and workspace symbols have explicit readiness handling. |
| P1 | M3: plugin release | Both plugins install, run, and clean up correctly on the declared support baseline. |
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

No implementation yet. Build commands, dependency choices, supported versions, and
measured integration results will be recorded when established.

## 7. References

- [SourceKit-LSP](https://github.com/swiftlang/sourcekit-lsp)
- [SourceKit-LSP extensions](https://github.com/swiftlang/sourcekit-lsp/blob/main/Contributor%20Documentation/LSP%20Extensions.md)
- [Claude Code's LSP integration](https://code.claude.com/docs/en/plugins/code-intelligence)
- [Codex plugin packaging](https://developers.openai.com/plugins/build/plugins)
- [Antigravity plugin authoring](https://antigravity.google/docs/build-plugins)

Recheck harness manifests and installed toolchain capabilities during M0. These
external interfaces can change independently of this project.
