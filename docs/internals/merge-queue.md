# Merge queue (daemon)

Decision: ADR 0061. Code: `Sources/PercolatorCore/MergeQueue/`, `Sessions/SessionManager+MergeQueue.swift` (worktree setup, trash, moving landed sessions), `PercolatorStore/MergeQueueTables.swift`. The invariants are in the area's `AGENTS.md`. The submit tool, consent, settings, delivery to sessions and the wire are #1591; until then only tests make a `MergeQueue`.

## Pieces

- `MergeQueue` (actor on its own serial queue; store writes are synchronous there): one `ProjectQueue` per project, one runner task per project, one job at a time (`Job.entry`, `Job.target`).
- `MergeQueueHost`: what the daemon supplies. `approval`, `returned` (false: offer it again later), `landed` (may repeat for one entry after a restart), `paused`, `working` (`KeepAwake.setLanding`), `prioritize` and `isBuilding` (`SlotMonitor`). `connect(slots:keepAwake:)` fills the last three.
- `QueueProcess`: a command in its own process group with stdout and stderr in one log file. `StallWatch` waits for it.
- Files: `<home>/merge-queue/<project>/queue` (the worktree; `queue-2`… after a removal) and `logs/<entry>/{setup,verify,push}.log`, `push.trace`; `logs/target` for a check of the target alone.
- Rows: `mergeQueue` (pause, last failed session, check due, worktree) and `mergeQueueEntry`, JSON payloads, both gone with the project and never restored from a backup (an old queue would push work removed or landed since).
- Refs: `refs/percolator/merge-queue/<entry>` keeps a submitted commit from being pruned until the entry leaves.

## A run

1. Approval present, the remote's one push URL as approved (git pushes to every URL a remote has), the remote's default branch still the approved one; else pause `settings`.
2. Fetch the target. Unreadable: pause `remote`.
3. The submitted commit or any commit an earlier push carried is on the target: landed.
4. Reset the worktree to the submitted commit, or make it. One git can't reset, and any `queue*` folder without a row (restored backup), is trashed and replaced; one a session or project works in is left alone and another folder used.
5. Rebase onto the target: commits as submitted, merges kept, `rerere` off, in a terminal's environment (signing). A conflict returns the entry (`conflict`); git stopping for another reason pauses `internalFailure`. Nothing left: landed.
6. `worktrees.setup` (copy, link, command) for every entry, earlier copies deleted first so the project's current files are used: its dependencies may have changed and hooks may need them. Failure returns (`setup`).
7. The approved command, in the login shell with `PERCOLATOR_QUEUE_BASE`, `_HEAD` and `_VERIFIED_BASE` (empty: none known). Skipped when the submitter verified exactly this commit and the rebase changed nothing. 0 passes; 75 is tried again after 1, 5 and 15 min, then pause `couldNotRun`; 30 min with no output and no xcslot job of the worktree ends it (`stalled`); anything else returns (`verify`). What it left running is ended.
8. Push (below). The commits in the queue's worktree never touch the main checkout or a session's branch.
9. Landed: the session's worktree moves to the landed commit if it is still at the submitted one, clean, and no ignored file is in the way, so its branch counts as merged. A project-folder session is never moved. Then `landed`.

## Push and settling

Stored first: state `pushing`, `pushes + 1`, `attempted += head`. git starts suspended, its pid, start time and boot time are stored, then it runs. A daemon that ends between those steps leaves at most a stopped process that never pushed; the stored intent is then settled as "not landed".

After the push ends the target is fetched again and decides:

| Remote | Report | Result |
| --- | --- | --- |
| has an attempted commit | any | landed |
| any | `pre-push` hook failed (`GIT_TRACE2_EVENT`, since the exit code can't tell it from a broken connection) | returned `rejected` |
| not moved | `[remote rejected]` | returned `rejected` |
| moved, or `[rejected]` | | again from step 1; after the third push pause `moved` |
| not moved | anything else | pause `remote` |
| can't be read | | pause `remote`, still `pushing`: settled on resume |

A push the last daemon started is polled (pid, start time, boot) until it ends, then settled the same way, except that its report is not used: not landed means rebase and verify again. The stall rule applies to a push too.

## Places

A session has one entry. Submitting again replaces a waiting entry in its place; a running one is stopped and the new commit goes next; one already pushing finishes and the new commit queues at the back. After a return the resubmission goes next, three times in a row, then to the back with the count at 0.

Two different sessions whose failures may be the target's (`setup`, `verify`, `stalled`) in a row: the target is checked alone before the second is told (the first already was). It fails: pause `target`. Then the second is told and the count starts over. A landing also clears it.

## Pause, removal, restart

- `pause` by the person stops a run (the entry waits again, ahead of later work) but not a push, which is settled even while paused (after a restart too). Every pause is stored and ends only by `resume`, which also gives each entry its three pushes back.
- `remove` answers false once the push has started.
- `start` puts `rebasing` and `verifying` entries back to waiting and settles a `pushing` one first. `unsettled` landings and `undelivered` returns are finished before new work.
- `stop` ends a command and leaves a push running.
- Project removal stops the queue first (a started push is waited for), then removes the worktree; the rows go with the project, then the refs. It holds every session's operation guard meanwhile, so `moveSessionToLanded` gives up instead of waiting for one.

## Upkeep

The worktree has no pool slot and doesn't count towards the pool. Removed after a week without use (`pruneWorktreePools`), by disk reclaim when idle, by the low-space monitor after all free slots. Disk usage shows it as a slot, held while the queue works. The newest 100 finished entries are kept, the newest 20 with logs. Build priority is renewed every minute for 5 min and never replaces another checkout's. The Mac stays awake while a queue works, unless `host.keepAwake` is off.
