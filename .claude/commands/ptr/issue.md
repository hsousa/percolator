---
argument-hint: "[issue number or URL]"
description: Work on a GitHub issue — intake, classify, design, test-first, implement, verify, review. Stops before commit/push.
---

# Work on a GitHub issue

Issue: $ARGUMENTS (empty → ask; `gh issue list -R hsousa/percolator`). AGENTS.md rules bind every step.

## 1. Intake

- `gh issue view <n> -R hsousa/percolator --comments`; download attached images/logs and use them.
- Blocked by or ordered after open issues → say so and wait (skip the rest of intake).
- Board → In Progress:

```bash
ITEM_ID=$(gh api graphql -f query='
  query($id: ID!) { node(id: $id) { ... on Issue { projectItems(first: 10) { nodes { id project { id } } } } } }' \
  -f id="$(gh issue view <n> -R hsousa/percolator --json id -q .id)" \
  | jq -r '.data.node.projectItems.nodes[] | select(.project.id == "PVT_kwHOAB-B8s4BnzZj") | .id')
gh project item-edit --project-id PVT_kwHOAB-B8s4BnzZj --id "$ITEM_ID" \
  --field-id PVTSSF_lAHOAB-B8s4BnzZjzhmWVLU --single-select-option-id 47fc9ee4
```

- Branch: `git fetch origin main`. On `main` (main checkout): `git pull --ff-only`. On a worktree base branch (`worktree-<dir>`, holds nothing): `git reset --hard origin/main`. Then `git switch -c claude/<n>-<slug>`. Already on a `claude/` branch → ask whether to continue on it. Any other branch in a worktree is a Percolator session's own (`ptr-NN` or older `wt-NN` slot, #817): keep its name (the daemon names it from the issue, #835; never `git branch -m`, never `switch -c`: a second branch strands the session's); if `git log origin/main..HEAD` is empty and the tree is clean, `git reset --hard origin/main`; otherwise ask. In a worktree never `cd`/`git -C` into the main checkout or `git switch main`. Debug state is shared across worktrees: never two Debug apps at once.

## 2. Classify

| Class | Test-first | UI test |
|---|---|---|
| `bug` (wrong value, crash, race) | regression test that fails today | if UI-flow bug |
| `new-logic` (daemon feature, protocol/model) | yes | optional |
| `new-flow` (sheet, route, tab, menu command, a11y id) | logic side | yes (write now, run at verify) |
| `polish` (copy, spacing, symbol) | skip, say why | skip, say why |

Mixed → strictest (bug > new-flow > new-logic > polish). Scope `small` ≤3 files, else `large`. Path: **routine** (default: bugs, features, refactors, tooling, wire additions following an existing pattern) or **design-heavy** (new subsystem, new wire/protocol design, security model, cross-layer change, epics, "needs design"). State class, scope, path. Design-heavy on a Sonnet session → say so: Opus fits (`/model`), switching now is cheap (small context).

## 3. Design

- **Routine:** approach in chat: files, approach, edge-path tests. Issue underspecified → `/ptr:grill` first. `AskUserQuestion` only for genuine decisions.
  - **Go on without waiting** only when ALL hold: the issue already states the approach (behaviour, where, tests), nothing is left to decide (no option you'd weigh, no scope you'd trim), and the diff touches no wire/protocol, persisted format, security/consent or ADR. Post the approach as a short note ("Proceeding: …", so the person can interrupt), then go to Implement in the same turn.
  - Otherwise wait for confirmation (never compact here: the compaction would continue you past it).
- **Design-heavy:** `/ptr:grill` (it records ADR / issue comment / sub-issues), then stop and hand off the sub-issue list. Implement only if the user says so.
- Turns design-heavy midway → stop, say so, switch.

## 4. Implement

- **Inline by default**: the main thread has the cached context; a subagent starts cold (system prompt, AGENTS.md, re-reads). Subagent only for independent chunks with disjoint files run in parallel, or a broad read-only sweep whose detail you won't need (`Explore`). Always pass `model: "sonnet"` (never inherit the session model, which may be Opus; a stronger one only when the user asks). Brief: goal, files, AGENTS.md rules touched, tests required, bounded Bash timeouts, on exit 124 stop and report the stuck test from the newest xcslot hang report, never `--ui`, never push.
- **Test-first** per class: failing test in the lowest package that can host it; run it, confirm it fails on an assertion, not a compile error.
- **Compact after the failing tests exist** (the context is re-read every turn): call `session_compact(focus: "the issue, the agreed approach, the failing tests, files touched", min_tokens: 250000)` and end the turn; it compacts when the turn ends, then you continue from the summary. It answers how large the context is and skips a small one. No such tool (older daemon) → skip.
- **Logic added later** (fix, review finding, iteration) gets its failing test in the same step, before the code. Never "tests at the end".
- **Edge-path tests are part of the task**: removal/deletion and what dangles after, restart/restore, races, persisted-format loading (older, newer, hostile), error codes and their consumers.
- **Bugs:** reproduce first, fix the root cause with evidence, not a guess. Three failed fixes → stop, question the approach, tell the user.
- Wire additions: bump `ProtocolVersion.current`, update `WireSurfaceTests`; new fields optional.
- Tokens: a screenshot costs ~0.5 MB of context. Prefer `browser_snapshot` / `simulator_ui_tree`; `*_screenshot` only for visual issues, once, after the change. Pipe long command output through `xcsift`/`tail`.

## 5. Verify

- Iterating: the touched package, filtered (`scripts/test.sh <Package> --filter <X> 2>&1 | xcsift -f toon -E`).
- Once at the end: one full run per affected package, no more. `scripts/affected-packages.sh` prints the lanes; run each (one plain call each, in the printed order, at most 2 in flight per worktree: more only queue behind each other and stretch every run, #838):
  - `<Package>` → `scripts/diff-coverage.sh <Package>`: the instrumented run IS the package's one full run and the coverage (exit 2 = tests failed, read the log it names; 1 = uncovered lines, handled in Review). Never also a plain `test.sh <Package>`, before or after it, on any tree.
  - `all` → `diff-coverage.sh` for each of the six packages (`affected-packages.sh` header), then `scripts/test.sh --host`.
  - `guards` (only when PercolatorProtocol isn't already a lane) → `scripts/test.sh PercolatorProtocol --filter 'AgentsDocSizeGuardTests|LayeringGuardTests|SuiteTimeLimitGuardTests|CancellableWaitGuardTests|WallClockWaitGuardTests|IndexAfterExpectGuardTests|SpawnInheritanceGuardTests|BlockingIOGuardTests|TestWindowReleaseGuardTests|TestWindowGuardTests|ManualClockSyncTests|BrowserRemoteInputTests|LoopbackSourceTests|PackageResolvedGuardTests'`.
  - `--host`, `--ios` → `scripts/test.sh <lane>`; `--mac` → `scripts/test.sh --mac 2>&1 | xcsift -f toon -E` (its warning count is the app's zero-warnings check); `--website` → `scripts/website.sh build`; `scripts/tests/<t>.sh` → run it.
  - `build:PercolatorUI` → `scripts/test.sh PercolatorUI --build`; `build:--ios` → `scripts/build.sh --ios` (Protocol wire changes: built, not tested).
  - `build:--mac` → `scripts/build.sh` (zero warnings). Printed only when no `--mac` lane is: `test --mac` builds the same app (scheme, Debug, macOS), so its xcsift warnings are the zero-warnings check. No Mac lane at all (Core, Slots, scripts, docs) → no app build: the app only embeds the daemon its package lane compiles.
  - `scripts/test.sh --ui -only-testing:PercolatorMacUITests/<Suite>` for UI-flow changes per the `apps/mac/UITests/AGENTS.md` run policy.
- All green → `scripts/verified-tree.sh record`: `/ptr:done` (any session) skips its verify while the tree matches; any edit invalidates it.
- No claim of passing without output from a run after the last edit. Failing target: fix the root cause; a failure that reproduces before your change → bisect, own bug issue, no retry loop.
- Green: `session_compact(focus: "the issue, files changed, verify results, the coverage output", min_tokens: 250000)` before Review, then end the turn.

## 6. Review

- One pass at the end. `small`: self-review `git diff origin/main...HEAD` against the checklist below. `large`: `/code-review medium`; `high` only when the diff touches protocol/wire, persisted formats, security/consent, or concurrency.
- **Coverage** first: Verify's `diff-coverage.sh` output (uncovered changed lines; `diff-coverage.sh --no-run <Package>` reprints it from the kept profile, no tests). Each uncovered line → write the test, or name it `manual: <why>` in the summary. Then the **coverage map**: one line per behaviour added/changed → covering test (`Suite/test`) or `manual: <why>`; executed is not asserted, so check the test actually checks it. "No test yet" is not a reason: write it. Mac app code (`apps/mac`) has no script: map only.
- Checklist: test posture per class (missing mandated test = blocker), AGENTS.md rules, cleanup on remove/delete, dangling refs, leaked processes/files, blank/broken UI states.
- Every finding: verify against the code, then **fix now** (anything this issue introduced, AGENTS.md/ADR contradictions, cheap polish in touched code; "minor" is no reason to defer) or **dismiss** with a one-line reason. **Follow-up issue** only when pre-existing or needing something unavailable now (real `claude`, a device, a decision) and harmless left open. Missing tests are never a follow-up.
- After review fixes: only the lanes of `scripts/affected-packages.sh -- <files the fixes touched>` (dependents included); a lane it doesn't print is not re-run (#759: `--mac`/`--ios` were half the same-tree re-runs). Never a full package run again: each package lane filtered to the affected suites (`scripts/test.sh <Package> --filter <Suite>`; it still builds the whole package, so dependents' compile breaks show); `--mac` filtered too (`scripts/test.sh --mac -only-testing:PercolatorMacTests/<Suite>`); `guards`, `--host`, `--ios`, `--website`, `build:*` and script tests as in Verify; `build.sh` only when that output prints `build:--mac`. Then `scripts/verified-tree.sh record`.
- Verify runs once per tree: re-run a lane only after an edit it covers (`scripts/affected-packages.sh -- <edited files>` prints it). A green lane is never re-run "to be sure", nor its command under another name (`build.sh` after `--mac`).

## 7. Present

Issue + title, class/scope, files by area, coverage map, skipped steps + why, verify status (counts, warnings), findings + dispositions, deviations from the issue, manual checks (only what can't be automated). Do not commit, push or close: hand off with "run `/ptr:done`".
