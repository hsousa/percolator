---
argument-hint: "[issue number or URL]"
description: Work on a GitHub issue — intake, classify, design, test-first, implement, verify, review. Stops before commit/push.
---

# Work on a GitHub issue

Issue: $ARGUMENTS (empty → ask; `gh issue list -R hsousa/percolator`).

## 1. Intake

- `gh issue view <n> -R hsousa/percolator --comments`; download attached images/logs and use them.
- Blocked by or ordered after open issues → say so and wait (skip the rest of intake).
- Status Backlog (not scoped) → say so; offer `/ptr:grill` instead of implementing.
- Issue status → In progress (`IS_kgAE`):

```bash
gh api graphql -f query='mutation($id: ID!) { setIssueStatus(input: {issueId: $id, statusId: "IS_kgAE"}) { clientMutationId } }' \
  -f id="$(gh issue view <n> -R hsousa/percolator --json id -q .id)"
```

- Branch: `git fetch origin main`. Main checkout on `main`: `git pull --ff-only`, then `git switch -c claude/<n>-<slug>`. Already on `claude/…` → ask whether to continue. In a Percolator session worktree (`ptr-NN`/`wt-NN`) the branch is the session's (daemon-named): keep it, never rename or `switch -c`; empty `git log origin/main..HEAD` + clean tree → `git reset --hard origin/main`, else ask. In a worktree never touch the main checkout or `git switch main`. Never two Debug apps at once (shared Debug state).

## 2. Classify

| Class | Test-first | UI test |
|---|---|---|
| `bug` (wrong value, crash, race) | regression test that fails today | if UI-flow bug |
| `new-logic` (daemon feature, protocol/model) | yes | optional |
| `new-flow` (sheet, route, tab, menu command, a11y id) | logic side | yes (write now, run at verify) |
| `polish` (copy, spacing, symbol) | skip, say why | skip, say why |

Mixed → strictest (bug > new-flow > new-logic > polish). Scope `small` ≤3 files, else `large`. Path: **routine** (default: bugs, features, refactors, tooling, wire additions on an existing pattern) or **design-heavy** (new subsystem, new wire/protocol design, security model, cross-layer, a Feature to break into sub-issues, "needs design"). State class, scope, path. Design-heavy on a Sonnet session → suggest Opus (`/model`) now.

## 3. Design

- **Routine:** approach in chat: files, approach, edge-path tests. Underspecified → `/ptr:grill` first.
  - **Go on without waiting** only when ALL hold: the issue states the approach (behaviour, where, tests), nothing is left to decide, and the diff touches no wire/protocol, persisted format, security/consent or ADR. Post "Proceeding: …" and implement in the same turn.
  - Otherwise wait for confirmation (never compact here: it would continue you past it; TaskStop background jobs you no longer need, or their notification wakes you past it).
- **Design-heavy:** `/ptr:grill`, then stop and hand off the sub-issue list. Implement only if told to.
- Turns design-heavy midway → stop, say so, switch.

## 4. Implement

- Subagents per root Context hygiene, `model: "sonnet"` unless the user asks otherwise. Brief: goal, files, rules touched, tests required, bounded Bash timeouts, exit 124 → stop and report the stuck test from the hang report, never `--ui`, never push.
- **Test-first** per class: failing test in the lowest package that can host it; confirm it fails on an assertion, not a compile error.
- Failing tests exist → `session_compact(focus: "the issue, the agreed approach, the failing tests, files touched", min_tokens: 250000)` and end the turn (it compacts at turn end; skips a small context; no tool → skip).
- Logic added later (fix, review finding) gets its failing test first, same step.
- Edge-path tests are part of the task: removal and what dangles after, restart/restore, races, persisted-format loading (older, newer, hostile), error codes and their consumers.
- Bugs: reproduce first, root cause with evidence. Three failed fixes → stop, question the approach, tell the user.
- Prefer `browser_snapshot`/`simulator_ui_tree` to screenshots (~0.5 MB each); one screenshot after a visual change.

## 5. Verify

- Iterating: `scripts/test.sh <Package> --filter <X> 2>&1 | xcsift -f toon -E`.
- Once at the end: each lane `scripts/affected-packages.sh` prints, one plain call each, printed order, ≤2 in flight per worktree. Lane → command:
  - `<Package>`, `all`: the next two lines; `build:<Package>` → `scripts/test.sh <Package> --build`; `guards` → `scripts/test.sh --guards`; `--host`/`--ios` → `scripts/test.sh <lane>`; `--mac` → `scripts/test.sh --mac 2>&1 | xcsift -f toon -E` (zero warnings); `build:--mac` → `scripts/build.sh 2>&1 | xcsift -f toon -E` (zero warnings); `build:--ios` → `scripts/build.sh --ios`; `--website` → `scripts/website.sh build`; `scripts/tests/<t>.sh` → run it.
  - `<Package>` → `scripts/diff-coverage.sh <Package>` (IS the package's one full run + coverage; exit 2 = tests failed, read the log it names; 1 = uncovered lines → Review). Never also a plain `test.sh <Package>`.
  - `all` → `diff-coverage.sh` per package (`affected-packages.sh` header lists them), then `scripts/test.sh --host`.
  - UI-flow changes: `scripts/test.sh --ui -only-testing:PercolatorMacUITests/<Suite>` per `apps/mac/UITests/AGENTS.md`.
- All green → `scripts/verified-tree.sh record` (`scripts/queue-verify.sh` in `/ptr:done` passes at once while the tree matches; any edit invalidates).
- No "passing" claim without a run after the last edit. A failure that reproduces before your change → bisect, own issue, no retry loop.
- Green → `session_compact(focus: "the issue, files changed, verify results, the coverage output", min_tokens: 250000)`, end the turn.

## 6. Review

- One pass. `small`: self-review `git diff origin/main...HEAD` against the checklist. `large`: `/code-review medium`; `high` only for protocol/wire, persisted formats, security/consent, concurrency.
- **Coverage** first: each uncovered line from Verify (`diff-coverage.sh --no-run <Package>` reprints) → write the test or `manual: <why>`. Then the **coverage map**: one line per behaviour added/changed → `Suite/test` that asserts it, or `manual: <why>`. "No test yet" is not a reason. `apps/mac`: map only.
- Checklist: mandated test missing = blocker; AGENTS.md rules; user-visible change → its docs page (`website/src/content/docs/docs/`) says it (`scripts/docs/check.sh`); cleanup on remove; dangling refs; leaked processes/files; blank/broken UI states.
- Each finding: verify against the code, then **fix now** (anything this issue introduced, AGENTS.md/ADR contradictions, cheap polish in touched code) or **dismiss** with a reason. Follow-up issue only if pre-existing or blocked on something unavailable (real `claude`, a device, a decision) and harmless. Missing tests are never a follow-up.
- After fixes: only the lanes of `scripts/affected-packages.sh -- <files the fixes touched>`, package lanes filtered to the affected suites (`--filter <Suite>`; `--mac -only-testing:PercolatorMacTests/<Suite>`). Never re-run a green lane without an edit it covers. Then `verified-tree.sh record`.

## 7. Present

Issue + title, class/scope, files by area, coverage map, skipped steps + why, verify status (counts, warnings), findings + dispositions, deviations from the issue, manual checks (only what can't be automated). No commit/push/close: hand off with "run `/ptr:done`".
