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
3. Branch: if on `main`, `git switch -c claude/<n>-<slug>`. Never commit to a branch you didn't create. If already on a feature branch, ask whether to continue on it.
4. Progress ledger: `.superpowers/sdd/progress.md` (git-ignored). Check it first (`cat`); tasks listed complete are DONE. Append one line per completed task so a compaction can't make you redo work.

## Phase B — Understand and classify

1. Explore with the `Explore` agent (parallel calls for independent areas); use a `fork` for open-ended root-cause reasoning. Read `git log`/`blame` only where code looks recently touched or has TODOs.
2. Load matching skills (e.g. `superpowers:brainstorming`, `superpowers:systematic-debugging` for bugs) before any design; say which in chat.
3. Classify, state it, and size the scope:

| Class | Examples | Test-first | UI test |
|---|---|---|---|
| `bug` | wrong value, crash, race | mandatory regression test that fails today | if it is a UI-flow bug |
| `new-logic` | daemon feature, protocol/model change | mandatory | optional |
| `new-flow` | sheet, route, tab, menu command, a11y id | cover the logic side | mandatory (written, run at verify) |
| `polish` | copy, spacing, symbol | skip, say why | skip, say why |

Mixed issues take the most rigorous class (bug > new-flow > new-logic > polish). Scope: `small` = ≤3 files and ≤2 tasks, otherwise `large`; when unsure pick `large`.

## Phase C — Design

- Clear, mechanical, or well-rooted → short plan in chat (files + approach); use `AskUserQuestion` only for genuine decisions; wait for confirmation.
- `new-flow`, fuzzy requirements, unclear root cause, wire/protocol additions, or anything an issue marks "needs design brainstorming" → `superpowers:brainstorming` → spec in `docs/superpowers/specs/` → `superpowers:writing-plans` → plan in `docs/superpowers/plans/`. Ask for a coarse task breakdown for `small`.
- Wire additions: bump `ProtocolVersion.current` and update `WireSurfaceTests`; new persisted/wire fields optional.

## Phase D — Implement

- **Test-first** (per the table): a subagent (or you, if <20 lines) writes the failing test in the lowest package that can host it (Swift Testing only); run just that test and confirm it fails on an assertion, not a compile error.
- **Implementation**: always via `superpowers:subagent-driven-development` — never do a multi-task implementation inline. Per task: brief (`scripts/task-brief`), implementer, task reviewer (spec + quality) via the review package, fix subagent for Critical/Important, ledger line. Pick models per the skill's model-selection guidance, always explicit.
- Small single-file fixes: one implementer and one combined reviewer are enough.
- Every dispatch brief ends with: *Run builds/tests in the foreground with a timeout, or wait on a background job in ONE Bash call. Never poll a log or status file per turn. If not done after ~30 minutes or ~150 turns, stop and report what's left.* Subagents never run `--ui` and never push.
- Write the UI test while implementing (new accessibility ids, launch args), but do not run it yet.

## Phase E — Verify

Package tests while iterating (`scripts/test.sh <Package> 2>&1 | xcsift -f toon -E`), then once at the end: all touched packages, `scripts/build.sh` (zero warnings), `scripts/test.sh --mac` if the app changed, `xcodebuild build-for-testing` implicitly via `--ui` if UI files changed.

**UI tests** follow the AGENTS.md policy: only for a UI-flow change or UI bug fix, scoped with `-only-testing:PercolatorMacUITests/<Suite>` (read the suite names from `apps/mac/UITests`), once, from the main thread, after announcing "UI tests will take over the screen for ~N min", in one foreground Bash call with a long timeout. Make sure Percolator Dev isn't running (⌘Q it) or every test fails with "Failed to terminate". Check `Executed N tests`; 0 means a wrong name or a missing xcodegen. Re-run only the failing suite (max 3, then ask). If failures reproduce on commits before your change, bisect first and file a separate bug instead of looping.

Never proceed with a failing target. Fix root causes; a flaky test gets its own issue (`/percolator:create-issue`), not a retry loop.

## Phase F — Review

- `small`: one combined reviewer on `scripts/review-package <base> HEAD`.
- `large`: the final whole-branch reviewer (`superpowers:requesting-code-review` template), most capable model, given the diff package, the spec/plan, the ledger's Minor findings to triage, and AGENTS.md. Read-only on the checkout.
- Critical/Important findings go to ONE fix subagent with the full list; re-run the covering tests, and re-run UI suites it names.
- File remaining Minors as one follow-up issue (`/percolator:create-issue`); don't silently drop them.

## Phase G — Present

Summarise: issue and title, class and scope, files by area (daemon / client / UI / app / tests), tests added with paths, skipped sub-steps with justification, build/test status (counts, zero warnings), review findings and dispositions, deviations from the issue/spec, and a manual-check list limited to what is genuinely manual (real `claude`, notifications, visual feel). Anything automatable gets a test, not a checklist line.

Do NOT push or close issues. Hand off to `/percolator:commit` for stray changes and `/percolator:done` to squash, rebase, and (with approval) push and close.
