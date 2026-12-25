# 0064. The merge queue remembers which checks passed

- Status: Accepted; amends 0061
- Issue: #1603

## Context

ADR 0061 skips the verify command only when a rebase changes nothing and the submitter says it verified that commit. After a refused or failed push, a restart or a resubmission the queue checks the same work again. `scripts/queue-verify.sh` avoids that for this repo with results per tree in the common git folder; every other project would have to write that itself, and the queue's worktree is no place for it: it is reset for every entry and may be replaced.

A skipped check ends in a push to people's main branch. The tree alone doesn't decide a result: a command may read the commits' messages, test only what differs from the base, and depends on the Mac it runs on.

## Decision

**Passes.** The daemon remembers the runs of the verify command it started itself and that passed, per project, and skips a run that would repeat one exactly: same command text, same base commit, same commits on top (files, messages, people, whether signed; not ids and dates, which a rebase changes), and the same surroundings as far as Percolator can see them: macOS, Xcode, the command's environment, and what prepares the worktree (its setup with the files it copies in, the build output it wipes). A pass counts for one day, from the start of its run, which bounds what Percolator can't see (another tool's update).

In doubt the checks run: when something can't be read, changed during the run, or the command changed the checkout; when the pass rests on a submitter's claim (`PERCOLATOR_QUEUE_VERIFIED_BASE`) this run doesn't have. A check of the target branch alone never uses a pass, and its failure forgets all of them. When no pass holds, a retry on the same base is a whole run: `PERCOLATOR_QUEUE_VERIFIED_BASE` no longer names the current base, which told the command there was nothing to check.

**Folder.** Verify commands get `PERCOLATOR_QUEUE_CACHE`, a folder of the project beside the queue's worktree, for partial results of their own. It is empty when there is none, and always for the target alone, so a command can't take a stored result there. Percolator deletes it whole: after a week without a run, on low disk space, when the target branch fails alone (what broke it may be in the stored results too), or with the project; never while a command runs. Until then its contents are the command's to tidy.

Rejected: the tree alone as the key (a reworded commit would skip a message check, another base a check of the difference); an hour (a push that failed in the evening is checked again) or a week (too long for what can't be seen); only macOS and Xcode (a changed `.env` goes unnoticed); deleting old files one by one (can break a command's cache); counting runs in sessions (an agent's word, which `verified` already covers for the exact commit).

## Consequences

- A retry costs a rebase, the setup and the push. A branch that moved is still checked again.
- A verify command that depends on something else that changes within a day (a remote service, a date) can be skipped wrongly for up to a day, only for exactly the same work.
- A command that changes tracked files is never remembered.
- The queue vouches for passes only. How long a command trusts its own results in the folder, and what it names them after, is the command's.
- Anything new that a result depends on must go into the key.
