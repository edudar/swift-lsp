# Swift LSP

Compiler-backed Swift navigation for Codex CLI and Antigravity CLI.

[Build and compatibility results](https://github.com/edudar/swift-lsp/actions/workflows/build.yml)
cover macOS 15, 26, and 27 on Apple Silicon.

M0 confirmed that installed plugins can invoke SourceKit-LSP through a shared client.
The current Python package is the feasibility prototype and its test evidence.
The release client will be implemented in Swift.

M1 builds the Swift release implementation: distribution and dependency decisions,
supported versions, a stable command contract, production lifecycle handling, and
installable plugins. The Swift package now provides the `swift-lsp` CLI (`definition`,
`hover`, `symbols`, `status`, and `stop`), persistent per-workspace/per-harness
SourceKit-LSP sessions, and plugin binary packaging (`scripts/package-plugin.sh`). M2
(indexed navigation) and M3 (clean-install harness qualification) remain ahead.

SourceKit system services required normally approved execution outside the harness's
shell sandbox in the trials. That permission workflow remains a release requirement.

See [the plan](docs/PLAN.md), [prototype findings](docs/plans/initial-release.md), and
[prototype reproduction instructions](docs/DEVELOPMENT.md).
