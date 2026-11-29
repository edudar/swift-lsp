# Swift LSP

Compiler-backed Swift navigation for Codex CLI and Antigravity CLI.

M0 confirmed that installed plugins can invoke SourceKit-LSP through a shared client.
The current Python package is the feasibility prototype and its test evidence. Python
has not been selected as the release implementation language.

M1 builds the release foundation: runtime and distribution decisions, supported
versions, a stable command contract, production lifecycle handling, and installable
plugins. Release implementation has not started.

SourceKit system services required normally approved execution outside the harness's
shell sandbox in the trials. That permission workflow remains a release requirement.

See [the plan](docs/PLAN.md), [prototype findings](docs/plans/initial-release.md), and
[prototype reproduction instructions](docs/DEVELOPMENT.md).
