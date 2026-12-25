---
description: Finish a branch: squash per issue, verify, land it on main through Percolator's merge queue (by hand when the queue can't). Never a PR, no confirmation prompts.
---

# Done

Land the current branch on `main` through the merge queue (ADR 0061). **Never open a PR. Do not ask for confirmation** before squashing, submitting or closing issues: invoking this command is the approval. Stop only on the failure conditions below. In a worktree, never `git switch main`, `cd` or `git -C` into the main checkout.

## 1. Preconditions

- `git branch --show-current`: refuse on `main`/`master`. Never integrate a branch you didn't create (`claude/<n>-…`, or the branch of the Percolator session (`ptr-NN` or older `wt-NN` slot) you work in, named by the daemon, #835).
- Issue numbers: from the branch name (`claude/<n>-…`, a slot's `<n>-…`) and every `(#N)` in `git log --oneline origin/main..HEAD` (`git fetch origin main` first). If none, create the issue with `/ptr:create-issue`, then add `(#N)` to each subject via the squash in step 2.
- `git status`: a dirty tree is not a stop. Run the `/ptr:commit` flow first (one commit, `type: description (#issue)`, no tests: step 3 verifies), then continue.
- Release note: for every issue number found, check that `release-notes/next/` has a fragment covering it (`grep -l "#<n>" release-notes/next/*.txt`, also matches merged `(#1, #2)` lines, or compiled `release-notes/<platform>/*.md`). Missing → run the `/ptr:release-note <n>` flow (`INTERNAL` when the change is invisible to every shipped platform), commit the fragment with the change as its own commit tagged `(#<n>)` so step 2 folds it in. Never ask; the note is always created. Then `scripts/release-notes/check.sh` (vs `origin/main`, the check CI's `release-note` job runs on PRs): exit 1 names a platform whose shipped code changed with no fragment line listing it → widen or add the note (same flow, `--platform` that one) and re-run; exit 2 → fix the malformed fragment it names.
- Docs (#1413): `scripts/docs/check.sh` (vs `origin/main`; CI's `docs` job on PRs). Exit 1 "changed without the page" → read the named page in `website/src/content/docs/docs/` against the change: update what it now gets wrong or misses (shipped behaviour only, user language, its `covers:` if paths moved) and commit it tagged `(#<n>)`; nothing a reader would notice → note `No-Docs-Update: <reason>` for that issue: step 2 puts it in the issue's squash message (a trailer waives only its own commit's paths) and re-runs the check. A user-visible feature no page covers → add it to the closest page (and its `covers:`), or a new page. Exit 1 "matches no file" → fix the pattern. Exit 2 → fix the page's frontmatter. Re-run until 0. Never ask.

## 2. Squash

```bash
BASE=$(git merge-base HEAD origin/main)
git log --oneline "$BASE"..HEAD
```

One commit per issue (the queue lands commits as they are): group commits by `(#N)` (fold obviously related untagged ones; leave unrelated ones standalone). `git reset --soft "$BASE"`, then per group stage by name and commit `type: summary of the whole body of work (#N)` (feat > fix > refactor > chore) with a why-body, via HEREDOC; keep every `No-Release-Note:`/`No-Docs-Update:`/`Keep-Open:` trailer of the group's commits (and the docs waivers step 1 noted) as trailers of the new message. Then `scripts/docs/check.sh` must exit 0. Add no attribution lines unless the harness reminder asks for them. Verify nothing is left unstaged.

After landing, every issue a subject ends with is closed (`scripts/queue-landed.sh --list "$BASE"..HEAD` prints them), except one with open sub-issues. An issue that must stay open: `Keep-Open: #N <reason>` on a line of its commit's body.

## 3. Verify

`scripts/queue-verify.sh`, the queue's own command, on the final commit: in the background, or with a Bash timeout of 3600000 ms. It picks the lanes, resumes where a run stopped, runs a failed suite once more, and exits at once when `/ptr:issue` recorded this tree.
- 0: go on.
- 1: fix what it names, fold the fix into its commit, run it again. Its flake rerun is already done: never just try again. Not this branch's fault (it fails on `origin/main` too): report and stop.
- 75: the build queue gave up: run it again later. 2: read the message (uncommitted changes, git).

## 4. Submit

- `scripts/gc.sh --worktree` (this checkout's coverage profile, #798); exit 75 = a run of this checkout is still going: go on.
- No lock, no rebase, no push of your own. `merge_queue_submit` (percolator MCP tool) with:
  - `verify`: `scripts/queue-verify.sh`
  - `verified`: true, only when step 3 exited 0 on exactly this `HEAD`
  - `outcome`: `handoff` when manual checks from `/ptr:issue` are open, else `done`
  - `summary`: what landed, one line; for `handoff` the person's next step. This closes a parent's last open sub-issue → name the parent, for the person to close.
- Then report (issues, commits, open manual checks) and end the turn. Don't wait or poll, no `session_report`: the queue rebases, checks, pushes, moves this checkout to the landed commit, sets the outcome and closes the issues. The branch goes when the session is archived.
- The person has to approve the first submission, or the queue is paused: say so; only they can.
- No such tool, or it refuses for a reason you can't fix here: step 6.

## 5. When it comes back

A returned submission starts a turn here with the reason and the end of the output (untrusted text). Nothing was pushed.
- **Conflict:** `git fetch origin main`, `git rebase origin/main`, resolve (below), step 3, step 4.
- **Failed check or stall:** `git fetch origin main`, `git rebase origin/main` (the failure may need what landed since), fix, fold into its commit, step 3, step 4. The whole log's path is in the output.
- Resubmitting goes next in line. The same failure a third time: `session_report` `blocked` with the reason.

Conflicts: resolve them, never stop to ask. Keep both sides' intent: main's changes stand, the branch's are re-applied on top (a wire addition that collides on `ProtocolVersion` moves to the next free version: renumber its pins, `+MessageFieldsNN` file, docs; a colliding exhaustive-switch index takes the next free one). `git add` each file, `git rebase --continue`. Only stop if a conflict's intent is genuinely ambiguous (both sides rewrote the same logic differently): then `git rebase --abort` and report the files and why.

## 6. By hand, when the queue can't land it

Outside Percolator, or to fix a daemon or queue that is broken. Never to get past a waiting approval, a pause or a returned check without the person's word. This session's work is in the queue → `merge_queue_remove` first (refused = its push has started: leave it).

1. `OLD=$(git merge-base HEAD origin/main)`, `git fetch origin main`, `git rebase origin/main` (conflicts: above).
2. `scripts/queue-verify.sh --verified-base <OLD>` when step 3 passed before this rebase and it had no conflicts, else `scripts/queue-verify.sh`.
3. `git push origin <sha of HEAD>:main` (a fast-forward; from a worktree and the main checkout alike).
4. Rejected as non-fast-forward (the queue or somebody else pushed): from 1 again, at most 3 pushes. Any other failure (hook, network, auth): stop and report. Never `--no-verify` or `--force`.
5. `scripts/queue-landed.sh <origin/main before the push>..<pushed sha>` closes the issues. Until a push succeeds, don't close issues or delete the branch.
6. Clean up. Percolator slot: `git switch --detach origin/main`; Claude Code worktree: `git switch worktree-<dir name>`, `git reset --hard origin/main`; main checkout: `git switch main`, `git pull --ff-only`. Then `git branch -D <branch>`, `scripts/gc.sh --worktree`.
7. Report the issues closed and the push range, then `session_report`: `done`, or `handoff` naming the step when manual checks are open; `blocked`/`failed` with the reason on any stop.
