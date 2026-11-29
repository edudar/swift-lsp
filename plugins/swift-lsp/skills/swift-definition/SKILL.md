---
name: swift-definition
description: Inspect definitions, type information, or file symbols in saved SwiftPM source files using SourceKit-LSP. Use for experimental Swift navigation.
---

Run the bundled `scripts/definition.py` with Python 3, resolving the script path
relative to this skill's directory, not the workspace or the plugin root:

```text
python3 -B <skill-directory>/scripts/definition.py --workspace <package-root> --file <absolute-source-path> --line <line> --column <column> --operation <definition|hover|symbols|status>
```

Inputs are one-based lines and Unicode-scalar columns. The script performs two
queries in one SourceKit-LSP process and prints a versioned JSON envelope with raw LSP results,
initialization/query durations, and server exit status. Output positions are zero-based
UTF-16. Report observed results, timings, and exit status. `symbols` needs no line or column.
The default operation is `definition`; `hover` returns type/documentation content.
Use `--operation status --workspace <package-root>` without a source file to report
the actual executable and negotiated capabilities. Status does not issue document queries.

Use returned semantic locations as evidence. If the command fails or returns no
locations, report that outcome; do not substitute text search as a successful lookup.
The experiment needs Xcode's SourceKit services and may fail in a restricted sandbox.
If services are denied, request permission to rerun the exact helper through the
harness's normal approval mechanism. Do not change sandbox settings or bypass approvals.
It reads saved files and may produce SwiftPM caches; it must not edit source files.
