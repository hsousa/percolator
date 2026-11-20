---
description: Finish a branch: verify, squash per issue, rebase on main, fast-forward main, push, close the issues, clean up. Never a PR, no confirmation prompts.
---

# Done

Integrate the current branch straight into `main` and push. **Never open a PR. Do not ask for confirmation** before squashing, pushing or closing issues: invoking this command is the approval. Stop only on the failure conditions below.

## 1. Preconditions

- `git branch --show-current`: refuse on `main`/`master`. Never integrate a branch you didn't create (`claude/<n>-…`, or the branch of the Percolator session (`wt-NN` slot) you work in, named by the daemon, #835).
- Issue numbers: from the branch name (`claude/<n>-…`, a slot's `<n>-…`) and every `(#N)` in `git log --oneline main..HEAD`. If none, create the issue with `/ptr:create-issue`, then add `(#N)` to each subject via the squash in step 4.
- `git status`: a dirty tree is not a stop. Run the `/ptr:commit` flow first (one commit, `type: description (#issue)`, no tests: step 3 verifies), then continue.
- Release note: for every issue number found, check that `release-notes/next/` has a fragment covering it (`grep -l "#<n>" release-notes/next/*.txt`, also matches merged `(#1, #2)` lines, or compiled `release-notes/<platform>/*.md`). Missing → run the `/ptr:release-note <n>` flow (`INTERNAL` when the change is invisible to every shipped platform), commit the fragment with the change as its own commit tagged `(#<n>)` so step 4 folds it in. Never ask; the note is always created.

## 2. Worktree or main checkout?

```bash
TOPLEVEL=$(git rev-parse --show-toplevel)
COMMON=$(git rev-parse --git-common-dir)   # inside TOPLEVEL => main checkout; outside => worktree
```

In a **worktree**, `main` is checked out elsewhere: never `git switch main`, never `cd` or `git -C` into the main checkout. Everything below works from inside the worktree with `origin/main` and a direct push, so the main checkout's branch and working state are never touched.

## 3. Verify

`scripts/verified-tree.sh check` exit 0 (`/ptr:issue` recorded this exact tree green, any session; commits, squashes and release notes keep the match): say "verified tree <hash>, skipping". Otherwise verify the lanes `scripts/affected-packages.sh` prints (one plain call each), with plain runs, no coverage:
- `all` → `scripts/test.sh 2>&1 | xcsift -f toon -E` (every package + browser host). `<Package>` → `scripts/test.sh <Package>`. `guards` (when PercolatorProtocol isn't a lane) → `scripts/test.sh PercolatorProtocol --filter 'AgentsDocSizeGuardTests|LayeringGuardTests|SuiteTimeLimitGuardTests|CancellableWaitGuardTests|WallClockWaitGuardTests|IndexAfterExpectGuardTests|SpawnInheritanceGuardTests|BlockingIOGuardTests|ManualClockSyncTests|BrowserRemoteInputTests|LoopbackSourceTests'`. `--host`/`--mac`/`--ios` → `scripts/test.sh <lane>`. `build:PercolatorUI` → `scripts/test.sh PercolatorUI --build`; `build:--ios` → `scripts/build.sh --ios`. `scripts/tests/<t>.sh` → run it.
- Always `scripts/build.sh 2>&1 | xcsift -f toon -E` (zero warnings).

A failing test: re-run just that suite once; a known flake (shell-spawn errors under load) that then passes is fine, anything else stops the flow. `--ui` only as AGENTS.md allows (scoped, once; on the local lane also announced), and never auto-run it from here.

## 4. Squash, then rebase

Squash first so conflicts surface on one commit.

```bash
git fetch origin main
BASE=$(git merge-base HEAD origin/main)
git log --oneline "$BASE"..HEAD
```

One commit per issue: group commits by `(#N)` (fold obviously related untagged ones; leave unrelated ones standalone). `git reset --soft "$BASE"`, then per group stage by name and commit `type: summary of the whole body of work (#N)` (feat > fix > refactor > chore) with a why-body, via HEREDOC. Add no attribution lines unless the harness reminder asks for them. Verify nothing is left unstaged, then:

```bash
git rebase origin/main
```

Conflicts: resolve them, never stop to ask. Keep both sides' intent: main's changes stand, the branch's are re-applied on top (a wire addition that collides on `ProtocolVersion` moves to the next free version: renumber its pins, `+MessageFieldsNN` file, docs; a colliding exhaustive-switch index takes the next free one). `git add` each file, `git rebase --continue`. Only stop if a conflict's intent is genuinely ambiguous (both sides rewrote the same logic differently): then `git rebase --abort` and report the files and why.

After the rebase, verify (step 3's lane commands) only what it can have broken. With parallel worktrees `main` has nearly always moved, so this runs on almost every `/ptr:done`; keep it to compile-level unless the two sides touched the same code (#759):
- **Conflicts:** the lanes of `scripts/affected-packages.sh -- <every conflicted file>`, plus the semantic check below.
- **Semantic conflicts (every rebase):** `R` = `<vbase>..origin/main` (`<vbase>` = `scripts/verified-tree.sh base`; no record: `$BASE` from above). Same code = a package dir (`packages/<P>/`, `tools/<P>/`, `helpers/browser-host/`, `apps/<a>/`) that both `git diff --name-only R` and `git diff --name-only origin/main...HEAD` touch. Then:
  - `guards` always (two AGENTS.md additions can pass the budget only apart), `scripts/build.sh` always.
  - Each lane shared by `scripts/affected-packages.sh --range R` and this branch's `scripts/affected-packages.sh` (`all` on either side = every lane of the other): a package touched on both sides → its full lane (`scripts/test.sh <P>`; an app → `--mac`/`--ios`); otherwise a package lane → `scripts/test.sh <P> --build` (compiles its tests: renamed/removed API shows), `--mac` → covered by `build.sh`, `--ios`/`build:--ios` → `scripts/build.sh --ios`, `--host` → `scripts/test.sh --host`, `scripts/tests/<t>.sh` → run it (seconds).

## 5. Integrate and push

**Main checkout:**
```bash
BRANCH=$(git branch --show-current)
git switch main && git pull --ff-only
git merge --ff-only "$BRANCH"
git push origin main
```

**Worktree:** push the tip straight to the remote `main` (a fast-forward, guaranteed by the rebase):
```bash
SHA=$(git rev-parse HEAD)
git push origin "$SHA":main
```

Non-fast-forward (`main` moved during verify): catch up and retry, at most 3 pushes in total. Each retry:
1. `PREV=$(git rev-parse origin/main)` (the tip you last rebased onto), `git fetch origin main`, `git rebase origin/main` (conflicts as in step 4).
2. Verify step 4's way with `R` = `$PREV..origin/main` (only the new commits), plus conflict lanes.
3. Push the new tip again.

After the 3rd rejection, or on any other push failure (hook, network, auth): stop and report. Never `--no-verify` or `--force`. Until a push succeeds, do NOT delete the branch or close issues.

## 6. Close issues

For every issue in the squashed history: `gh issue close <n> -R hsousa/percolator` (no comment). Report, don't close, epics whose children are now all closed.

## 7. Clean up

**Main checkout:** `git branch -d "$BRANCH"`.

**Worktree:** return to the worktree's base branch, then delete the branch:
```bash
git fetch origin main
git switch "worktree-$(basename "$TOPLEVEL")" && git reset --hard origin/main   # Claude Code worktree (.claude/worktrees/ptr-N)
git switch --detach origin/main                                              # no such branch: Percolator wt-NN slot (#817)
git branch -D "$BRANCH"
```
Run the second line only when the first's `switch` fails. Never create a base branch in a Percolator slot: the session follows HEAD, a detached one owns nothing to leak.
The main checkout's local `main` stays behind `origin/main` until someone pulls there; mention it, it's cosmetic.

Delete a remote copy of the branch if one exists (`git push origin --delete "$BRANCH"`, ignore "not found").

Disk (#798), both cases: `scripts/gc.sh --worktree` (this checkout's coverage profile; run output and stale builds are the daemon's `disk.disposable`, #807). Report its `freed` line. Exit 75 = a ticket of this checkout is still running: report it, don't wait or retry.

## 8. Report

Issues closed, commits merged, push range (`old..new main -> main`), and the state of `main`. Hand-off notes (manual checks) from `/ptr:issue`'s summary stay in the issue summary, not here.
