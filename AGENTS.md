# Working on Swift LSP

Instructions for every coding agent and every contributor in this repository, collected
from the maintainer's feedback. Follow them without being asked again. This file is the
single source for project instructions. Harness-specific instruction files should point
here rather than duplicate these rules.

When present, read [README.md](README.md) (project overview),
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) (build, test, layout), and
[docs/PLAN.md](docs/PLAN.md) (decisions, architecture, milestones). Read the relevant
parts of the plan before changing behaviour. Do not assume these files or a build and
CI setup already exist.

When instructions conflict, the maintainer's instruction in the current task wins, then
this file, then the project plan when present, then the patterns in existing code.

## Task modes and scope

- **Modes:**
  - *Implement or fix:* follow the full workflow below (design, test-first, verify, stop
    for approval).
  - *Review:* read-only unless asked to edit. Check claims against the code and by
    running tests rather than speculating.
  - *Question or explain:* read-only; make no edits.
  - *Docs-only:* edit documentation only; skip builds and tests.
- **Scope control:** touch only what the task requires. Don't reformat untouched files or
  refactor nearby code; note pre-existing issues in your summary instead. Ask before
  adding external SwiftPM dependencies, weakening process or filesystem isolation, or
  changing behaviour outside the agreed project scope.
- **Ambiguity:** stop and ask when instructions conflict, scope is unclear, or a change
  alters user-visible behaviour not settled in the project plan or current task. For minor
  implementation choices within the plan, pick the plain option and state the assumption
  in your handoff.

## How to write code

1. **Interface first, then tests, then implementation.** Define the types, protocols and
   signatures with doc comments and minimal compiling stub bodies. Write fully functional
   tests that assert the intended behaviour, and watch those assertions fail because the
   implementation is missing. Never use `fatalError("Implementation incoming")`, an
   unconditional failure, or a placeholder assertion to manufacture a failing test.
   Then implement until the tests pass. This is the order of work, not of commits:
   never commit a stub.
2. **Bugs: one commit each.** Each bug gets its own failing test → fix → verify, and its
   own commit. Order fixes so each commit is safe on its own (a fix that surfaces new
   errors lands after the fix that handles them). See "Commits and pushing" for when to
   stop for approval.
3. **Plan before big work.** For multi-part work, write a plan with severity or priority,
   get it reviewed, then implement.
   - Put the entry points needed for real verification early in the commit sequence:
     CLI commands, options, plugin and skill wiring, and other ways to invoke a feature.
     Deliver them as soon as the underlying path can safely run, so the maintainer can
     enable, disable and exercise each increment. Don't leave a milestone effectively
     inaccessible until its final steps; unit tests and test-only entry points don't
     replace manual verification.
   - A milestone starts with its plan saved as `docs/plans/<milestone>.md` (for example
     `docs/plans/initial-release.md`): context, decisions, behaviour, the commit sequence,
     and how it's verified.
   - A review's fix list is saved as `docs/reviews/<topic>.md`: the findings, their
     severity (P0–P3, defined in "Code review" below), and the commit sequence that
     fixes them.
   - Keep the file true while the work is in progress (status line, changed steps).
     Once the work is done the file is frozen; PLAN.md's "As built" notes are the
     record. The one later edit allowed is adding a link to a review in `docs/reviews/`
     that fixes something the plan delivered.
4. **Prove it end to end.** A feature isn't done because unit tests pass. Verify it
   against a real SourceKit-LSP process and a fixture workspace, and through each
   affected harness integration. Milestones must deliver something usable on real files.

## Code design

These rules apply to code you write or change. Existing code may not follow them:
don't copy its violations into new code, and don't refactor code outside your task
to fix them. Note what you saw in the summary instead (or in the project plan if it's
worth scheduling). Where the rules conflict, the earlier one wins.

The rules govern the project's own code and logic. Where the language, a framework or
the standard library sets a convention, the convention wins: overrides and protocol
conformances keep the framework's signatures (an `animated: Bool` parameter, a
delegate method), and APIs modelled on the standard library may follow its shape
(`popFirst()` both changes state and returns a value).

1. **Correct and readable before clever.** Code is read far more than it's written.
   Prefer the plain version unless a measurement says otherwise.
2. **Names say what things mean.** Name variables, types and functions after what
   they are in the problem, not their type or role in the code (`pendingRequests`, not
   `list2`; no `Manager`, `Helper`, `Util`, `Data`, `Info`). A name that needs a
   comment to explain it is the wrong name. Booleans read as facts (`isDirty`,
   `canRename`).
3. **One responsibility per unit.** A type or module has one reason to change. If
   describing it takes "and", or its parts don't use each other's state, split it.
   A function does one thing at one level of abstraction: it either decides or does
   the detail, not both. Extract when a block needs a comment to say what it does,
   not to reach a line count.
4. **Dependencies point inward.** Domain logic doesn't depend on UI, frameworks,
   storage or the OS; those depend on it. Business rules must be testable without
   a window, a disk or a network. Pass dependencies in (initialiser parameters);
   don't reach for globals or singletons from inside the logic. Where a test needs
   to stand in for the outer side, cross the boundary with a small protocol owned
   by the inner side; that test double is the second implementation rule 5 asks for.
5. **No speculative abstraction.** Add a protocol, generic, layer or extension
   point only when there's a second implementation or a test double that needs it
   now. Duplicate twice before extracting a shared helper (rule of three), and
   only merge code that changes for the same reason. This is about sharing code
   between call sites; extracting a block inside one unit to name it (rule 3)
   needs no second use.
6. **No hidden effects.** A function either answers a question or changes state,
   not both, and its name says which. Don't mutate arguments or shared state
   that the signature doesn't make obvious. Prefer values and immutability;
   keep mutable state in one owner.
7. **Errors are explicit.** Handle or propagate every error; never swallow one
   silently or turn it into a default value without saying why. Validate at the
   boundary, then trust the data inside. No force-unwraps or `fatalError` for
   conditions that can happen at runtime.
8. **Small, honest interfaces.** Keep things as private as possible. Few
   parameters (group related ones into a type past about three); no Boolean flag
   that switches a function between two behaviours: write two functions.
9. **Tests are code too.** Each test checks one behaviour, has a name that states
   it, and is fast, independent and repeatable. A unit test asserts one specific
   operation (or a closely related chain) and its result. Split scenarios that exercise
   independent operations so a failure identifies the broken behaviour immediately;
   keep broader scenarios in integration or end-to-end tests. Test through public
   behaviour, not private details (see also "Verifying" below).
10. **Every comment has a reason to exist.** A comment that restates what the code
    already says is noise: it costs reading time and goes stale when the code
    changes. Delete it, or improve the names until it isn't needed.
    - Keep a comment only when it says something the code can't: why it's done
      this way, a constraint or invariant, a trade-off or rejected alternative, a
      workaround and what it works around, or a reference (a plan section, a bug,
      a spec).
    - Public declarations whose contract isn't obvious from the signature get a
      doc comment stating it: what it promises, what it expects, what it throws,
      which thread or actor it runs on. Distinguish internal module boundaries
      from interfaces exposed to plugin authors or users.
    - Test: if deleting the comment loses no information a reader couldn't get
      from the code in a few seconds, delete it.
    - No commented-out code, no changelogs or author notes in comments (that's what
      version control is for), no `TODO` without where it's tracked.

11. **Meaningful numbers have names.** Do not scatter magic numbers through source or
    test files. Express meaningful numeric values as constants with names describing
    what they represent (limits, sizes, durations, offsets, or fixture dimensions).
    Keep constants close to the behavior they govern; share them when they represent
    the same contract. Ordinary counting and indexing literals need no extra names.

Before handing back a change, check its diff against this list and fix what it
breaks, or say why you didn't.

## Concurrency and performance

- **Concurrency:** use Swift 6 strict concurrency for Swift code. Keep blocking file and
  subprocess I/O and large-collection work off actors that coordinate requests, on
  bounded background queues or I/O pools. Pass immutable `Sendable` values across actor
  boundaries and keep shared mutable state in one owner. State read from synchronous
  code that cannot `await` uses lock-protected APIs (such as `Mutex`), not actors.
- **Existing patterns:** follow the patterns already established in the project first.
  Introduce a new pattern only when no existing one fits.
- **Performance:** measure before optimizing (code-design rule 1) and record before/after
  numbers in the plan or commit message. Keep memory and concurrent work bounded; avoid
  rescanning an entire workspace for every request.

## Code review

Judge changes against "Code design", the agreed project constraints,
concurrency and sandbox safety, and test coverage.

- **Severity scale** (also used in `docs/reviews/<topic>.md` and fix plans):
  - **P0 (Critical):** data loss, crash, security or sandbox breach, or data
    race/corruption. Blocks commit/merge.
  - **P1 (High):** broken behaviour, request-processing stall, leak, or missing error
    handling on a real path. Blocks commit/merge.
  - **P2 (Medium):** edge-case bug, missing test for non-trivial logic, or clear
    design-rule violation in new code. Fix before closing the milestone.
  - **P3 (Low):** clarity, naming, minor cleanup, or non-blocking polish.
- **Findings format:** cite `file:line`, severity, what fails (or which rule is broken),
  and a concrete fix. Verify suspected issues in the code or with a test instead of
  guessing. Separate pre-existing issues from issues introduced by the diff.

## Verifying

After changes to code, tests, or build configuration — and before committing them —
run the relevant build, lint, unit, and integration checks documented for this project.
A change that touches only documentation needs no builds or tests. Until the project
has a build and CI setup, do not copy commands or platform requirements from another
repository; document the chosen checks in `docs/DEVELOPMENT.md` when establishing them.

- **Failing baseline:** before implementing, run the smallest relevant check that
  demonstrates the intended failure, such as a filtered unit test for logic or a
  targeted integration run for behaviour that needs a real SourceKit-LSP process. Don't
  run the full suite just to establish this baseline.
- **Selective and full verification:** after implementing, run the checks covering the
  changed modules and everything downstream of them; changes to build configuration,
  CI, scripts, or code with unclear reach need the full suite. For concurrency changes,
  also run the affected tests under Thread Sanitizer (`swift test --sanitize=thread`).
  Selective verification is enough before a local commit. Before pushing, run the full
  documented suite (the phases in `scripts/ci/check.sh`) against the complete outgoing
  change set. Never describe selective results as full verification.
- **Reuse results:** approval to commit does not by itself require another run. Rerun
  only when code, tests, build settings, dependencies, or relevant environment
  conditions changed since verification; otherwise stage the approved files, check the
  staged diff and commit. Documentation-only edits don't invalidate earlier results.
- **Tests actually ran:** a passing test command counts only if its output shows the
  expected tests executed. A filter that matches nothing, or a test process that exits
  before reporting, is not a pass.
- **CI is authoritative:** CI must pass on every configuration in its matrix, not only
  the local toolchain; code accepted only by the newest compiler breaks CI. When local
  lint or formatting disagrees with CI's tool version, CI is right.
- Verify protocol behaviour with deterministic tests and real SourceKit-LSP integration
  tests where applicable. Exercise affected plugin integrations in their target harnesses.
- Test the declared toolchain and platform support. Do not assume a CI matrix,
  architecture requirement, or minimum OS version before the project defines one.
- Tests leave nothing behind: use isolated temporary workspaces, remove temporary files,
  and terminate subprocesses. Do not write to user preferences or modify real projects.
- Don't keep tests that can't fail, such as constants checked against themselves. Check
  process permissions in an integration environment where they actually apply.
- **Test frameworks:** use Swift Testing (`import Testing`, `@Test`, `#expect`) for
  Swift logic tests; use XCTest (`import XCTest`) for `measure` performance tests.
- **No flaky timing tests:** avoid wall-clock sleeps and fixed wall-time thresholds in
  tests. Use deterministic synchronization (signals, continuations, injected seams) or
  calibrated/CPU-time gates for stall checks.
- **Honest reporting:** never claim a check passed unless you ran it after your final edit
  and saw it pass. If a check could not run or was skipped (for example sandbox limits
  or a docs-only change), state which check and why.

### Verifying in a sandboxed worker

- Keep temporary files and caches in writable project or temporary directories.
- Give build and test processes bounded execution time. On timeout, stop the process
  and report the tail of its log; don't rerun it unchanged.
- Filter tests to the targets of the modules the worker changed. Turn SwiftPM's own
  sandbox off (`--disable-sandbox`; it can't nest inside Seatbelt) and point `TMPDIR`
  and `CLANG_MODULE_CACHE_PATH` at a gitignored folder under `.build/`.
- Report checks that fail because required services or subprocesses are denied. Do not
  change tests to pass around an environmental restriction.
- Unfiltered suites and real-server or harness checks that the sandbox blocks stay with
  the unsandboxed coordinator, which runs the applicable checks before commit and the
  full suite before push.
- Name every filtered or skipped check in the handoff. Complete required checks in an
  environment that supports them before claiming full verification.

## Commits and pushing

- **Commit only when the maintainer says "commit"; push only when they say "push"**
  ("commit and push" means both). "Push when the check passes" means wait for CI green.
- **By default, stop after each logical change.** Implement and verify one commit's worth
  of work, then wait for approval before committing or starting the next. Never pile
  several fixes or steps into one dirty working tree. New code is reviewed before it's
  committed, so this is always the rule for implementation work.
- **Batches only when told.** The maintainer may say to commit and carry on, usually for
  a list of bug fixes. Then commit each fix on its own once it's verified and move to the
  next without pausing. Stop and ask if a fix turns out bigger or different than planned.
- Each commit is **one logical change**, builds, and passes its applicable checks.
  Aim for **at most 250 changed lines**, counting tests and docs but not generated
  files (such as generated protocol bindings); going over is fine
  only to keep one logical change together, and **350 is the hard limit**. Split
  larger work into a sequence of commits.
- Never commit failing or disabled tests.
- **Commit messages:** short imperative subject or `<Area>: <subject>` (for example
  `LSP:`, `CLI:`, `Plugins:`, `Tests:`, `Docs:`, `Plans:`), plain text without
  emoji, then a body saying what changed and why.
- **Git safety:** work on `main` unless asked to use a branch. Never force-push, rewrite
  or amend pushed history, or run destructive commands (`git reset --hard`,
  `git checkout -- .`, `git clean -fd`) without explicit approval. Stage only the files
  belonging to your change (`git add <paths>`); never use `git add -A` or `git commit -a`
  so unrelated or parallel work in the tree is left untouched.
- **Handoff summary:** when handing back a change or stopping for approval, briefly
  report: (1) what changed and why, (2) verification results (exact checks run or
  skipped and why), (3) assumptions made or deviations from these rules, and
  (4) pre-existing issues noticed outside scope.

## Documentation

- **Read before changing behaviour:** when present, check the relevant sections of
  [docs/PLAN.md](docs/PLAN.md) (decisions, architecture, milestones) and
  [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) (build, test, module layout) before designing
  or editing code.
- **When to create docs:** a milestone plan in `docs/plans/` and a review's fix list in
  `docs/reviews/`, as described in "Plan before big work". Don't create other side
  documents for decisions; fold them into `docs/PLAN.md`.
- **When to update docs:**
  - [docs/PLAN.md](docs/PLAN.md) — update in the same piece of work whenever code changes
    structure, decisions, or behaviour: keep architecture tables accurate, record how
    features were built in "As built" notes, and record deferred items and their intended
    milestones.
  - [README.md](README.md) — update for user-facing changes (what works today, roadmap).
  - [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) — update when build commands, test workflows,
    CI, or module/source layout change.
- **Public repository hygiene:** never include personal file names or other private details
  in docs or commits (describe test files by folder, not by name).
- **Style:** keep prose concise and plain (no emoji), wrap Markdown lines at ~90–95
  characters, and cite project plan decisions by their actual ID or section when present.
