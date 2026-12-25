---
description: Finish a branch: verify, squash per issue, rebase on main, fast-forward main, push, close the issues, clean up. Never a PR, no confirmation prompts.
---

# Done

Integrate the current branch straight into `main` and push. **Never open a PR. Do not ask for confirmation** before squashing, pushing or closing issues: invoking this command is the approval. Stop only on the failure conditions below.

## 1. Preconditions

- `git branch --show-current`: refuse on `main`/`master`. Never integrate a branch you didn't create (`claude/<n>-…`, or the branch of the Percolator session (`ptr-NN` or older `wt-NN` slot) you work in, named by the daemon, #835).
- Issue numbers: from the branch name (`claude/<n>-…`, a slot's `<n>-…`) and every `(#N)` in `git log --oneline main..HEAD`. If none, create the issue with `/ptr:create-issue`, then add `(#N)` to each subject via the squash in step 4.
- `git status`: a dirty tree is not a stop. Run the `/ptr:commit` flow first (one commit, `type: description (#issue)`, no tests: step 3 verifies), then continue.
- Release note: for every issue number found, check that `release-notes/next/` has a fragment covering it (`grep -l "#<n>" release-notes/next/*.txt`, also matches merged `(#1, #2)` lines, or compiled `release-notes/<platform>/*.md`). Missing → run the `/ptr:release-note <n>` flow (`INTERNAL` when the change is invisible to every shipped platform), commit the fragment with the change as its own commit tagged `(#<n>)` so step 4 folds it in. Never ask; the note is always created. Then `scripts/release-notes/check.sh` (vs `origin/main`, the check CI's `release-note` job runs on PRs): exit 1 names a platform whose shipped code changed with no fragment line listing it → widen or add the note (same flow, `--platform` that one) and re-run; exit 2 → fix the malformed fragment it names.
- Docs (#1413): `scripts/docs/check.sh` (vs `origin/main`; CI's `docs` job on PRs). Exit 1 "changed without the page" → read the named page in `website/src/content/docs/docs/` against the change: update what it now gets wrong or misses (shipped behaviour only, user language, its `covers:` if paths moved) and commit it tagged `(#<n>)`; nothing a reader would notice → note `No-Docs-Update: <reason>` for that issue: step 4 puts it in the issue's squash message (a trailer waives only its own commit's paths) and re-runs the check. A user-visible feature no page covers → add it to the closest page (and its `covers:`), or a new page. Exit 1 "matches no file" → fix the pattern. Exit 2 → fix the page's frontmatter. Re-run until 0. Never ask.

## 2. Worktree or main checkout?

```bash
TOPLEVEL=$(git rev-parse --show-toplevel)
COMMON=$(git rev-parse --git-common-dir)   # inside TOPLEVEL => main checkout; outside => worktree
```

In a **worktree**, `main` is checked out elsewhere: never `git switch main`, never `cd` or `git -C` into the main checkout. Everything below works from inside the worktree with `origin/main` and a direct push, so the main checkout's branch and working state are never touched.

## 3. Verify

`scripts/verified-tree.sh check` exit 0 (`/ptr:issue` recorded this exact tree green, any session; commits, squashes and release notes keep the match): say "verified tree <hash>, skipping". Otherwise verify the lanes `scripts/affected-packages.sh` prints (one plain call each, at most 2 in flight), with plain runs, no coverage. Lane → command (also for step 5's `--rebase` lanes):
- `all` → `scripts/test.sh 2>&1 | xcsift -f toon -E` (every package + browser host). `<Package>` → `scripts/test.sh <Package>`; `build:<Package>` → `scripts/test.sh <Package> --build`. `guards` → `scripts/test.sh --guards`. `--host`/`--ios` → `scripts/test.sh <lane>`; `--mac` → `scripts/test.sh --mac 2>&1 | xcsift -f toon -E` (zero warnings: it builds the app `build.sh` would). `build:--mac` → `scripts/build.sh 2>&1 | xcsift -f toon -E` (zero warnings); `build:--ios` → `scripts/build.sh --ios`. `--website` → `scripts/website.sh build`. `scripts/tests/<t>.sh` → run it.
- No lane printed (docs, release notes, commands) → nothing to verify.

A failing test: re-run just that suite once; a known flake (shell-spawn errors under load) that then passes is fine, anything else stops the flow. `--ui` only as AGENTS.md allows (scoped, once; on the local lane also announced), and never auto-run it from here.

## 4. Squash

Squash first so conflicts surface on one commit. Outside the lock: it needs no current `main`.

```bash
BASE=$(git merge-base HEAD origin/main)
git log --oneline "$BASE"..HEAD
```

One commit per issue: group commits by `(#N)` (fold obviously related untagged ones; leave unrelated ones standalone). `git reset --soft "$BASE"`, then per group stage by name and commit `type: summary of the whole body of work (#N)` (feat > fix > refactor > chore) with a why-body, via HEREDOC; keep every `No-Release-Note:`/`No-Docs-Update:` trailer of the group's commits (and the docs waivers step 1 noted) as trailers of the new message. Then `scripts/docs/check.sh` must exit 0. Add no attribution lines unless the harness reminder asks for them. Verify nothing is left unstaged.

## 5. Catch up, lock, rebase, verify the rebase, push

One worktree at a time integrates (#838), so do the slow part outside the lock (#1589): the hold covers only what landed since.

**Catch up** (no lock):
1. `git fetch origin main`, `git rev-parse origin/main` (note the sha: other worktrees' fetches move the ref), `git rebase <sha>` (conflicts: below).
2. Verify what the rebase can have broken (below) up to `<sha>`; green or nothing to verify → `scripts/verified-tree.sh record`.

**Lock:** then `scripts/integrate-lock.sh acquire` (xcslot pool `integrate`; run it with `run_in_background`). Exit 0 = held → go on.
- Still waiting: catch up again whenever `origin/main` moved; a check still running when the lock is granted finishes under it. With nothing to catch up, wait with `scripts/integrate-lock.sh wait` (background/Monitor; silent, never write your own `status | grep` loop: `status` prints `integrate-lock: held`, not `held`).
- Exit 75 (gave up after 3h, or not held): don't stop or ask; catch up and `acquire` again to rejoin the line. Only after the 3rd give-up in a row: report and stop.
- Exit 1 or 2: read acquire's output, report, stop.

The lock is tied to this agent session (it frees if the session dies) and capped at 60m. From here **every** exit path, push or stop, runs `scripts/integrate-lock.sh release` first; release right after the push succeeds, before step 6.

**Under the lock:** catch up once more (usually nothing or a small delta), then push.

Conflicts: resolve them, never stop to ask. Keep both sides' intent: main's changes stand, the branch's are re-applied on top (a wire addition that collides on `ProtocolVersion` moves to the next free version: renumber its pins, `+MessageFieldsNN` file, docs; a colliding exhaustive-switch index takes the next free one). `git add` each file, `git rebase --continue`. Only stop if a conflict's intent is genuinely ambiguous (both sides rewrote the same logic differently): then `git rebase --abort`, release (if held or waiting), and report the files and why.

Verify only what the rebase can have broken, with step 3's lane commands (one plain call each):
- `scripts/affected-packages.sh --rebase <vbase>..<sha>` (`<vbase>` = `scripts/verified-tree.sh base`, read before recording: each catch-up covers only what landed since the last; no record: `$BASE` from step 4): the lanes main's new commits and the branch both reach, at compile level unless both touched that code (its header). Nothing printed → nothing to verify (docs-only main, disjoint areas).
- Conflicts: plus the lanes of `scripts/affected-packages.sh -- <every conflicted file>`.
- No `--mac` or `--ios` full lane beside its `build:` twin: the full lane builds the same app.

Push. Right before each push, `scripts/integrate-lock.sh status` must exit 0 (= held); otherwise (the 60m cap hit during a long verify) acquire again, then take the non-fast-forward retry path below.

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

Non-fast-forward (rare under the lock: a push from outside it, e.g. the person's): catch up and retry, at most 3 pushes in total, holding the lock. Each retry:
1. `git rev-parse origin/main` (the tip you last rebased onto: note the sha), `git fetch origin main`, `git rebase origin/main` (conflicts as above).
2. Verify only the delta: `scripts/affected-packages.sh --rebase <that sha>..origin/main` (literal sha), plus conflict lanes.
3. Push the new tip again.

After the 3rd rejection, or on any other push failure (hook, network, auth): release, stop and report. Never `--no-verify` or `--force`. Until a push succeeds, do NOT delete the branch or close issues.

## 6. Close issues

For every issue in the squashed history: `gh issue close <n> -R hsousa/percolator` (no comment; closing sets the issue status Done). Report, don't close, parent issues whose sub-issues are now all closed.

## 7. Clean up

**Main checkout:** `git branch -d "$BRANCH"`.

**Worktree:** return to the worktree's base branch, then delete the branch:
```bash
git fetch origin main
git switch "worktree-$(basename "$TOPLEVEL")" && git reset --hard origin/main   # Claude Code worktree (.claude/worktrees/ptr-N)
git switch --detach origin/main                                              # no such branch: Percolator ptr-NN / wt-NN slot (#817)
git branch -D "$BRANCH"
```
Run the second line only when the first's `switch` fails. Never create a base branch in a Percolator slot: the session follows HEAD, a detached one owns nothing to leak.
The main checkout's local `main` stays behind `origin/main` until someone pulls there; mention it, it's cosmetic.

Delete a remote copy of the branch if one exists (`git push origin --delete "$BRANCH"`, ignore "not found").

Disk (#798), both cases: `scripts/gc.sh --worktree` (this checkout's coverage profile; run output and stale builds are the daemon's `disk.disposable`, #807). Report its `freed` line. Exit 75 = a ticket of this checkout is still running: report it, don't wait or retry.

## 8. Report

Issues closed, commits merged, push range (`old..new main -> main`), and the state of `main`. Hand-off notes (manual checks) from `/ptr:issue`'s summary stay in the issue summary, not here.

Last step, after the report text: `session_report` (percolator MCP tool) — `done` with the gist (issues closed, push range) when pushed; `handoff` naming the step when manual checks from `/ptr:issue` are still open; `blocked`/`failed` with the reason on any stop above.
