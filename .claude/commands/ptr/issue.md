---
argument-hint: "[issue number or URL]"
description: Work on a GitHub issue — fetch context, classify, design, test-first, implement via subagents, verify, review. Stops before commit/push.
---

# Work on a GitHub issue

Issue: $ARGUMENTS (if empty, ask which; `gh issue list -R hsousa/percolator` shows open ones).

Read AGENTS.md first; its rules (layering, wire/protocol, daemon-only side effects, UI-test run policy, zero warnings) bind every phase and every subagent. Subagents auto-load it; still restate the rules a task touches in its brief.

## Phase A — Intake

1. `gh issue view <n> -R hsousa/percolator` (body, labels, comments; download attached images/logs and use them). Use only `gh` (private repo).
2. Dependencies: if the issue is blocked by or sub-issue-ordered after open issues, say so and wait for direction.
3. Move to In Progress (the project's Status field is how parallel sessions see what is being worked on). The item always exists: new issues are added to the project automatically. If the dependency check stopped you, skip this.

```bash
ITEM_ID=$(gh api graphql -f query='
  query($id: ID!) { node(id: $id) { ... on Issue { projectItems(first: 10) { nodes { id project { id } } } } } }' \
  -f id="$(gh issue view <n> -R hsousa/percolator --json id -q .id)" \
  | jq -r '.data.node.projectItems.nodes[] | select(.project.id == "PVT_kwHOAB-B8s4BnzZj") | .id')
gh project item-edit --project-id PVT_kwHOAB-B8s4BnzZj --id "$ITEM_ID" \
  --field-id PVTSSF_lAHOAB-B8s4BnzZjzhmWVLU --single-select-option-id 47fc9ee4
```
4. Worktree check: `git rev-parse --show-toplevel` vs `git rev-parse --git-common-dir` (common dir outside the toplevel = worktree). In a worktree never `cd`/`git -C` into the main checkout, and never `git switch main` (it is checked out elsewhere); work only with `main`/`origin/main` refs from inside this worktree. Each worktree has its own git-ignored `.superpowers/` ledger, its own DerivedData (Xcode keys it by project path) and a freshly generated `Percolator.xcodeproj` (the scripts run `xcodegen`). Debug state is shared (`~/.percolator-dev`, the `.debug` LaunchAgent label and the one "Percolator Dev" app), so never run two Debug apps at once across worktrees. `scripts/test.sh --ui` runs in a Tart VM when the Mac has one, which is isolated from all of that; only its local fallback (no VM: CI, another Mac) shares the screen and that state, so there never run two `--ui` lanes at once across worktrees nor while another session may be using the screen.
5. Branch: `git fetch origin main`. On `main` (main checkout): `git pull --ff-only`, then `git switch -c claude/<n>-<slug>`. On a worktree's base branch (`worktree-<dir>`, not a `claude/` branch): `git reset --hard origin/main` first (it holds nothing of value), then `git switch -c claude/<n>-<slug>`. Never commit to a branch you didn't create. If already on a `claude/` branch, ask whether to continue on it.
6. Progress ledger: `.superpowers/sdd/progress.md` (git-ignored, per worktree). Optional, for multi-chunk work: it may hold lines from an earlier issue in this worktree, so if its first line names another issue, truncate it; append one line per completed chunk so a compaction can't make you redo work.

## Model policy (every subagent dispatch)

Always pass `model` explicitly on every `Agent` call; never let a dispatch inherit the session model or pick a pricier one silently. Routine work is small and well-shaped, so implementation is transcription plus testing, not the hard-thinking step.

| Job | Runner | Model |
|---|---|---|
| Design, decisions, ADRs, classification, synthesis | main thread | session model (the hard-thinking step) |
| Exploration, mechanical test writing | `Explore` / `general-purpose` | `sonnet` |
| Implementers, task reviewers | fresh `general-purpose` | `sonnet` |
| Fix subagents | fresh `general-purpose` | same tier as the task being fixed |
| Final whole-branch review (`large`) | fresh `general-purpose` | most capable model (`opus`) |

- Escalate an implementer to a stronger model only when it reports BLOCKED, or the task is design-heavy. Any model above the session's own is a choice to surface to the user (`AskUserQuestion` or a line in chat), never made silently.
- `fork` always runs on the session model (a `model` override is ignored): use it only for open-ended reasoning that needs this conversation, never for implementers or reviewers.
- Only `/ptr:issue` dispatches subagents; `ptr:done`, `ptr:commit`, `ptr:create-issue`, `ptr:release-note` run inline and need no model choice. A command that starts dispatching must pass an explicit model per this table.

## Phase B — Understand and classify

1. Explore with the `Explore` agent (`model: "sonnet"`, parallel calls for independent areas); use a `fork` for open-ended root-cause reasoning. Read `git log`/`blame` only where code looks recently touched or has TODOs.
2. Load matching cheap skills (`superpowers:test-driven-development`, `superpowers:systematic-debugging` for bugs, `superpowers:verification-before-completion` before claiming done); say which in chat. `superpowers:brainstorming` only on the design path (Phase C); never `writing-plans`.
3. Classify, state it, and size the scope:

| Class | Examples | Test-first | UI test |
|---|---|---|---|
| `bug` | wrong value, crash, race | mandatory regression test that fails today | if it is a UI-flow bug |
| `new-logic` | daemon feature, protocol/model change | mandatory | optional |
| `new-flow` | sheet, route, tab, menu command, a11y id | cover the logic side | mandatory (written, run at verify) |
| `polish` | copy, spacing, symbol | skip, say why | skip, say why |

Mixed issues take the most rigorous class (bug > new-flow > new-logic > polish). Scope: `small` = ≤3 files, otherwise `large`.

4. Pick the path, state it:
   - **Routine** (default): bugs, small and mid features, refactors, tooling with a clear shape, including wire additions that follow an existing pattern. No spec, no plan file.
   - **Design-heavy**: new subsystem, new wire/protocol design, security model, cross-cutting change touching several layers, epics (like #313, #385), or an issue marked "needs design brainstorming". Its output is decisions plus sub-issues, not code.
   When unsure and the shape is clear after exploring, routine. If routine work turns out design-heavy midway, stop, say so, switch.

## Phase C — Design

**Routine path**: short approach in chat (files + approach, edge-path tests listed); `AskUserQuestion` only for genuine decisions; wait for confirmation. No file is written. Wire additions: bump `ProtocolVersion.current` and update `WireSurfaceTests`; new persisted/wire fields optional.

**Design-heavy path**: `superpowers:brainstorming` (decisions, constraints, rejected options), then:
1. Hard-to-reverse architectural decisions (wire format, persisted schema, security model, layering, third-party dependency) get an ADR: copy `docs/adr/template.md` to `docs/adr/NNNN-slug.md` (next number from `docs/adr/README.md`), one page, add the index line. ADRs are never rewritten; a later decision supersedes with a new ADR and marks the old status `Superseded by NNNN`.
2. Everything else goes into the issue (comment) and, once built, AGENTS.md invariants of the owning dir.
3. Split into sub-issues with `/ptr:create-issue` (parent epic, blocked-by order). No spec or plan file in `docs/`.
4. Stop. Each sub-issue is later worked on the routine path. Hand off with the sub-issue list; do not implement in this session unless the user says so.

## Phase D — Implement

- **Test-first** (per the table): a subagent (or you, if <20 lines) writes the failing test in the lowest package that can host it (Swift Testing only, every `@Suite` with `.timeLimit(...)`: AGENTS.md Rules); run just that test and confirm it fails on an assertion, not a compile error.
- **Implementation**: do it in the main thread when it fits (≤ ~3 files or tightly coupled edits). Larger or mechanical parts of a `large` issue: one `general-purpose` implementer per independent chunk (brief via `scripts/task-brief` or written in the dispatch), parallel only when files are disjoint. Models per "Model policy" above; always explicit. No per-task reviewer: review once in Phase F. Optional ledger `.superpowers/sdd/progress.md` for multi-chunk work.
- Every dispatch brief ends with: *Every test and build Bash call carries a bounded `timeout` (Bash tool param, at most 10 min foreground; longer: run in background and wait in ONE call). Never poll a log or status file per turn. On any timeout or hang (exit 124 or tool timeout) STOP: report the stuck test from the newest xcslot hang report (`<xcslot home>/v1/hangs/`, section "tests started, not finished"); never retry blindly. If not done after ~30 minutes or ~150 turns, stop and report what's left.* Subagents never run `--ui` and never push.
- **Edge-path tests are part of every task, not polish.** The approach (and each dispatch brief) lists the failure-path tests it needs, beyond the happy path: removal/deletion and what dangles afterwards, restore/restart, concurrency and races, persisted-format loading (older, newer, hostile input), error codes and their consumers. Briefs state that missing tests for code written are an Important finding, never Minor. Work is not done while a reviewer-named test gap is open.
- Write the UI test while implementing (new accessibility ids, launch args), but do not run it yet.

## Phase E — Verify

Package tests while iterating (`scripts/test.sh <Package> 2>&1 | xcsift -f toon -E`), then once at the end: all touched packages, `scripts/build.sh` (zero warnings), `scripts/test.sh --mac` if the app changed, `xcodebuild build-for-testing` implicitly via `--ui` if UI files changed.

**UI tests** follow the AGENTS.md policy: call `scripts/test.sh --ui …`, which uses the VM lane when this Mac has one (no screen takeover, no announcement needed, any worktree or background subagent may run it) and the local lane otherwise. Only for a UI-flow change or UI bug fix, scoped with `-only-testing:PercolatorMacUITests/<Suite>` (read the suite names from `apps/mac/UITests`), once, in one foreground Bash call with a long timeout, piped through `xcsift -f toon -E`. **Local lane only** (the script prints "no VM lane here"): run it from the main thread after announcing "UI tests will take over the screen for ~N min", and make sure Percolator Dev isn't running (⌘Q it) or every test fails with "Failed to terminate". Check `Executed N tests`; 0 means a wrong name or a missing xcodegen. Re-run only the failing suite (max 3, then ask). If failures reproduce on commits before your change, bisect first and file a separate bug instead of looping.

Never proceed with a failing target. Fix root causes; a flaky test gets its own issue (`/ptr:create-issue`), not a retry loop.

## Phase F — Review

- Review once, at the end, no per-task reviews. `small`: one combined reviewer (`sonnet`) on `scripts/review-package <base> HEAD`.
- Test posture is part of every review: bug → regression test present; new-logic → unit tests present; new-flow → UI test present (compiled or run); wire/persisted change → `WireSurfaceTests`/decoding tests; any skipped sub-step has its justification. A missing mandated test is Important.
- `large`: the final whole-branch reviewer (`superpowers:requesting-code-review` template), the one exception to the Sonnet default: most capable model (`model: "opus"`, surfaced to the user if above the session's own), given the diff package, the issue text, the ledger's Minor findings if any, and AGENTS.md. Read-only on the checkout.
- Critical/Important findings go to ONE fix subagent (same model tier as the task being fixed) with the full list; re-run the covering tests, and re-run UI suites it names.
- **Strict gate (from `/snout:issue`): every finding is fixed or dismissed.** Verify each finding against the code first (a fresh reviewer can misread scope); never fix on trust alone. Then:
  - **Fix now** (one fix subagent, tests included) anything that is a defect or rough edge in behaviour this issue introduced (dangling references, leaked processes/files, blank or broken UI states, missing cleanup on remove/delete), contradicts an ADR or AGENTS.md rule, is a wire change that is free while the version is unreleased on this branch (brittle string matching, ignored parameters), is cheap polish in code this issue wrote, or is small in files the branch already touches. "Minor", "nit" and "cosmetic" are not reasons to defer.
  - **Dismiss** with a one-line technical justification when the finding is wrong, moot, already handled elsewhere, or scope-expanding with no caller (YAGNI). Record every dismissal in Phase G.
  - **Follow-up issue** is the exception, not an outlet for loose ends. Allowed only when ALL hold: the problem is not caused by this issue's behaviour (pre-existing, or an unrelated flake: its own bug issue); it needs something unavailable now (real `claude`, a device, a design decision) or would widen scope into new subsystems; and leaving it open cannot produce wrong behaviour, data loss or a broken UI for the person using the merged feature. State in Phase G why each filed item qualifies. If the follow-up lists more than a handful of items, re-triage before filing.
  - **Missing tests are never a follow-up.** A test gap for code this issue wrote is a blocker: write the test.
- Single pass: after remediation re-run only the affected verifiers; no second multi-agent review.

## Phase G — Present

First, a **test coverage audit**: enumerate every behaviour this issue added or changed and mark it unit-testable, UI-testable or manual-only. Write all unit/UI-testable tests now (dispatch a `sonnet` subagent for non-trivial ones), re-run the affected targets, and re-run the full package lane once. A behaviour is NOT manual-only because a test doesn't exist yet or is inconvenient to write; "we don't have a test for this yet" is the prompt to write one.

Summarise: issue and title, class and scope, files by area (daemon / client / UI / app / tests), tests added with paths, skipped sub-steps with justification, build/test status (counts, zero warnings), review findings and dispositions (each Minor: fixed, dropped with reason, or filed with the reason it qualifies as a follow-up), deviations from the issue (and ADR, if any), and a manual-check list limited to what is genuinely manual (real `claude`, notifications, visual feel). Anything automatable gets a test, not a checklist line.

Do NOT commit, push or close issues from here. Hand off with just "run `/ptr:done`": it commits stray changes, creates the release note if none exists, then squashes, rebases, fast-forwards `main`, pushes, closes the issues and cleans up (no PR, no prompts; it works in a worktree too).
