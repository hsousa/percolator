# Merge queue (daemon)

Decisions: ADR 0061, 0063. Code: `Sources/PercolatorCore/MergeQueue/`, `Sessions/SessionManager+MergeQueue.swift` (worktree setup, trash, moving landed sessions), `+MergeQueueEvents` (returns, landings, archive), `Server/RequestHandler+MergeQueue.swift`, `PercolatorStore/MergeQueueTables.swift`; tools `PercolatorMCPKit/MergeQueueTools.swift`, wire `PercolatorProtocol/MergeQueue.swift`, client `DaemonStore+MergeQueue.swift`. The invariants are in the area's `AGENTS.md`.

## Pieces

- `MergeQueue` (actor on its own serial queue; store writes are synchronous there): one `ProjectQueue` per project, one runner task per project, one job at a time (`Job.entry`, `Job.target`; `Job.landed` while `mergeQueue.landed` runs).
- `MergeQueueHost`: what the daemon supplies: `settings` (`LandingSettings` from the files it is given), `returned` (`MergeQueueDelivery`: taken, later, impossible), `landed`, `archive`, `notice`, the three notifications (`paused`, `consentRequested`, `undeliverable`), `working` (`KeepAwake.setLanding`), `prioritize` and `isBuilding` (`SlotMonitor`). Filled by the two `connect` calls in `Daemon.makeMergeQueue`.
- Order in `Daemon`: `setMergeQueue` before serving, `restore()` before the first Welcome (shows, runs nothing), `start()` after `reapOrphans` and the continued turns, `stop()` at shutdown.
- `MergeQueueLink`: what `SessionManager` asks of the queue (`hold`, `withdraw`, `count`, `deliver`, `notTaken`, `configChanged`, the worktree).
- `QueueProcess`: a command in its own process group with stdout and stderr in one log file. `StallWatch` waits for it.
- Files: `<home>/merge-queue/<project>/queue` (the worktree; `queue-2`… after a removal) and `logs/<entry>/{setup,verify,push,landed}.log`, `push.trace`; `logs/target` for a check of the target alone.
- Rows: `mergeQueue` (pause, last failed session, check due, worktree, consent) and `mergeQueueEntry`, JSON payloads, both gone with the project and never restored from a backup (an old queue would push work removed or landed since).
- Refs: `refs/percolator/merge-queue/<entry>` keeps a submitted commit from being pruned until the entry leaves.

## A run

1. Approval present (Consent below), the remote's one push URL as approved (git pushes to every URL a remote has), the remote's default branch still the approved one; else pause `settings`.
2. Fetch the target. Unreadable: pause `remote`. The approval is read again with that commit's settings (and once more before the push): not covered any more, the entry waits for an answer.
3. The submitted commit or any commit an earlier push carried is on the target: landed.
4. Reset the worktree to the submitted commit, or make it. One git can't reset, and any `queue*` folder without a row (restored backup), is trashed and replaced; one a session or project works in is left alone and another folder used.
5. Rebase onto the target: commits as submitted, merges kept, `rerere` off, in a terminal's environment (signing). A conflict returns the entry (`conflict`); git stopping for another reason pauses `internalFailure`. Nothing left: landed.
6. `worktrees.setup` (copy, link, command) for every entry, earlier copies deleted first so the project's current files are used: its dependencies may have changed and hooks may need them. Failure returns (`setup`).
7. The approved command, in the login shell with `PERCOLATOR_QUEUE_BASE`, `_HEAD` and `_VERIFIED_BASE` (empty: none known). Skipped when the submitter verified exactly this commit with exactly this command and the rebase changed nothing; `_VERIFIED_BASE` counts for that command only too. `BASE == HEAD`: the target alone, so the command must run everything (said in the submit tool). 0 passes; 75 is tried again after 1, 5 and 15 min, then pause `couldNotRun`; 30 min with no output and no xcslot job of the worktree ends it (`stalled`); anything else returns (`verify`). What it left running is ended.
8. Push (below). The commits in the queue's worktree never touch the main checkout or a session's branch.
9. Landed: the session's worktree moves to the landed commit if it is still at the submitted one, clean, and no ignored file is in the way, so its branch counts as merged. A project-folder session is never moved. Then what follows a landing (Sessions below).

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
| the remote or its branch is gone | | waiting again, pause `settings`: the next target is asked about, `attempted` still says what landed |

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

## Consent

- Stored (`MergeQueueStoredConsent`): target (remote, push URL, branch), command (nil: none), the trusted command last seen, up to 20 answered proposals. Deleted with the project and by `forgetRevocableRows` on a restore.
- Target of a submission: the approved one while the remote still pushes there; else `origin` or the only remote, its one push URL, the branch it calls its default (30 s, else the one recorded at the clone).
- `covers`: same target, and the trusted command, or no proposal, or the approved or an answered one. Anything else is held: a waiting entry with `awaitsConsent`, skipped by `nextJob`, replaced and removed like any other. `refreshConsent` applies it anew before every pick, after a config or trust change and at start; a run started under another command starts over.
- Settings (`LandingSettings`, ADR 0063): global < the target commit's `.percolator.json` (< its tracked `.percolator.local.json`) < the person's untracked, trusted local file. `landingFiles(at:)` reads regular blobs of at most 1 MiB with git, never the working tree; the last commit's are kept in memory. What git can't read (a missing object) pauses `internalFailure`, never a missing approval (`approval(_:at:)` throws). Outside a run the commit is the last fetched; never fetched: without, and the run asks once it has the commit.
- A shared command runs only when the consent holds its exact text (`sharedVerify`, `sharedLanded`); the person's own needs none here. Consents from before 0063 are carried over once from the shared trust (`carryOverLandingTrust`).
- The command that applies: `mergeQueue.verify`, else the approved one. Once that key was seen and is gone, or a file can't be read, the approval no longer holds and the person is asked again. A `landed` that is gone asks nothing. An answer can't change a configured command, which is read without invisible characters: what runs is what is shown.
- The request is derived from the oldest held entry, never stored; its id hashes target, command, whether it is configured, and the branch's `landed` when there is one. Allowing it covers every held entry that asks the same and moves all waiting ones to that target; a run under another approval starts over; a `settings` pause ends. Declining returns the entries that ask it (`declined`). An answer to another id is `notFound` and publishes what is asked now: a fetch outside the queue may have changed it.
- Resuming a `settings` pause reads the target again, so a changed default branch asks instead of pausing again.
- Withdrawing it stops a run (not a started push) and holds everything.

## Sessions

- Returned: `takeReturned` starts a turn (`TurnKind.mergeQueue`) on the submitting agent, else the session's default one. In a turn, at a usage limit, draining, or its project being removed: later. Offered again after a successful turn or any of the daemon's own (idle compaction), a limit reset (before the bare "continue"), the end of a drain, a reopened agent, and at start. A turn refused by a limit marks the entry undelivered again. No agent, folder or prompt support: the person is notified once and it stays offered; an archived session's is dropped.
- The prompt (`MergeQueueText.returnedBody`): the daemon's words, then at most 8 KB of plain output between markers with a new random id, named untrusted, tag openers replaced. A rebuilt transcript shows its first bullet as the notice (`ClaudeAdapter.injectedNotice`).
- Landed, each step once also over restarts: the checkout moves; `noteLanded` sets the submitted outcome unless the session said or did something newer (an outcome reported, a prompt of the person's that got a turn (`movedOn`, stored with the entry), new work in the checkout; a hand-off reported while it was still queued is replaced) and the parent hears `reported`, else `landed`; `mergeQueue.landed`, read from the landed commit, runs in the queue's worktree there (a text not approved, because this landing changed it, is skipped with a notice: no failure, `skippedLanded`); Archive When Landed. A failed `landed` or a skipped archive is a notice in the transcript and on the entry, never a notification.
- `mergeQueue.landed` cut short by a shutdown runs again: it must bear that.
- Archive: `sessionQueued` while an entry is live, checked before every other refusal, children included; `removeFromQueue` takes it out once nothing else refuses, never a started push. An archive marks its session before it asks, a submission asks after it is stored, so one of the two sees the other.
- Archive When Landed (the person's, kept with the entry and its resubmission) archives as without `force` and skips on a hand-off, new work, anything running, a failed `landed`.

## Wire (235, 236)

`Snapshot.mergeQueues` and `mergeQueue.updated` (whole project queue, coalesced, no output but a pause's); logs only by `mergeQueue.log` (last 256 KB each). Tools: `submit`, `status`, `remove` for their own session, answered with a `MergeQueueTicket`; the rest is denied to them. `answerConsent`, `forgetConsent`, `resume`, `setArchiveWhenLanded` and changing `mergeQueue.*` in the person's file are the person's (in a repository file it only counts once on the target and approved there); pausing and removing only hold back and are open to every client. A project removal without `force` is `sessionBusy` while entries are in the queue; clients warn from `entries`.

`startedAt` on the wire is the current run's start (`runStartedAt`); the entry's own `startedAt` stays the first one.

## Upkeep

The worktree has no pool slot and doesn't count towards the pool. Removed after a week without use (`pruneWorktreePools`), by disk reclaim when idle, by the low-space monitor after all free slots. Disk usage shows it as a slot, held while the queue works. The newest 100 finished entries are kept, the newest 20 with logs. Build priority is renewed every minute for 5 min and never replaces another checkout's. The Mac stays awake while a queue works, unless `host.keepAwake` is off.
