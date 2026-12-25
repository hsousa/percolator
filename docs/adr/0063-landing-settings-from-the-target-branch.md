# 0063. Landing settings come from the target branch, and the project folder follows it

- Status: Accepted; amends 0061; amended by 0065
- Issue: #1600, #1605

## Context

ADR 0061 reads `mergeQueue.verify` and `mergeQueue.landed` from the project folder's `.percolator.json` and never moves that checkout. Nothing else moves it either, so it falls behind the remote (about 250 commits in #1594): a landed change to these settings has no effect, a deleted script is still called, and the person's editor and root sessions show old code. The two keys also share one approval hash with every other trusted key of the file, so a changed queue command withholds the person's env, terminals and permission mode.

## Decision

Amends 0061 on where its settings come from, how they are approved, and the main checkout.

**Landing settings** (`mergeQueue.*`, and any later setting about how work lands) take their shared value from the `.percolator.json` in the target branch's commit: the one a run rebases onto, or outside a run the last one fetched. Precedence stays that of every setting: global, shared, then the person's `.percolator.local.json`. A local file git tracks is the repository's and is read from the same commit. Everything else, `worktrees.setup` included, stays with the project folder.

- **Approval:** by exact text, on the queue's consent card, which shows `verify` and `landed` and is stored with the consent. The two keys leave the shared file's trust hash; stored hashes are converted once. The person's untracked local file keeps its own gate.
- **A new or changed command** holds every submission until the person answers. A `verify` that disappears, or a file that can't be read, asks again too: never a silent landing without checks. A removed `landed` asks nothing.
- **A landing that itself changes `landed`** skips it for that landing, with a notice. `landed` is read from the landed commit.

**The project folder** is brought to the target branch's commit by the daemon, fast-forward only, once the queue is approved, unless `mergeQueue.updateProjectFolder` is false. Conditions: on the target branch without commits of its own, nothing uncommitted, no git operation under way, no untracked or ignored file in the way, and nothing running there that Percolator knows of (a turn, a background task, a terminal command, a build in the queue). It is tried after a landing and, while behind, when something there ends, at startup and every 15 minutes, without the network. The repository's `post-merge` hook runs with a time limit, as after `git pull`. The project page shows how far behind the folder is and why. Its Update button (the person's) fetches first and may override only "something runs there", after a confirmation.

Rejected: the target's file over the person's (the reverse of every other setting); approval in the project's trust review (one hash for two files, Mac only); the old command while a new one waits (lands under a check the branch no longer asks for); running the old `landed` (its script may be gone) or holding the landing for an answer; `worktrees.setup` from the target (one key, two sources and approvals; its `copy` reads the folder); a folder update for any open session or by scanning processes (one idle session or shell blocks it for good); fetching on a timer; skipping `post-merge`.

## Consequences

- A submitted branch still can't change the command that checks it. The target's file is untrusted text until approved, wherever it is read.
- A shared value edited in the project folder applies only once it is on the target branch; clients say so.
- The daemon moves the main checkout in exactly one place, never with a merge commit, rebase, stash, reset or branch switch. A failed or interrupted update never undoes a landing or pauses the queue.
- Pulling changes nothing about trust: other commands the update brings still need approval.
- A build started outside the build queue, in Xcode for example, can see files change under it. The setting is the answer.
