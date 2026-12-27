# Merge queue (daemon)

Decisions: ADR 0061, 0063, 0064. Code: `Sources/PercolatorCore/MergeQueue/`, `Sessions/SessionManager+MergeQueue.swift` (worktree setup, trash, moving landed sessions, what runs in the project folder), `+MergeQueueEvents` (returns, landings, archive), `Server/RequestHandler+MergeQueue.swift`, `PercolatorStore/MergeQueueTables.swift`; tools `PercolatorMCPKit/MergeQueueTools.swift`, wire `PercolatorProtocol/MergeQueue.swift`, client `DaemonStore+MergeQueue.swift`. The invariants are in the area's `AGENTS.md`.

## Pieces

- `MergeQueue` (actor on its own serial queue; store writes are synchronous there): one `ProjectQueue` per project, one runner task per project, one job at a time (`Job.entry`, `Job.target`; `Job.landed` while `mergeQueue.landed` runs).
- `MergeQueueHost`: what the daemon supplies: `settings` (`LandingSettings` from the files it is given), `returned` (`MergeQueueDelivery`: taken, later, impossible), `landed`, `archive`, `notice`, the three notifications (`paused`, `consentRequested`, `undeliverable`), `working` (`KeepAwake.setLanding`), `prioritize` and `isBuilding` (`SlotMonitor`). Filled by the two `connect` calls in `Daemon.makeMergeQueue`.
- Order in `Daemon`: `setMergeQueue` before serving, `restore()` before the first Welcome (shows, runs nothing), `start()` after `reapOrphans` and the continued turns, `stop()` at shutdown.
- `MergeQueueLink`: what `SessionManager` asks of the queue (`hold`, `withdraw`, `count`, `deliver`, `notTaken`, `configChanged`, the worktree).
- `QueueProcess`: a command in its own process group with stdout and stderr in one log file. `StallWatch` waits for it.
- Files: `<home>/merge-queue/<project>/ptr-queue` (the worktree; `ptr-queue-2`… after a removal; `queue`, `queue-2`… are older ones, used until replaced) and `logs/<entry>/{setup,verify,push,landed}.log`, `push.trace`; `logs/target` for a check of the target alone; `cache` (`PERCOLATOR_QUEUE_CACHE`, Passes below).
- Rows: `mergeQueue` (pause, last failed session, check due, worktree, consent) and `mergeQueueEntry`, JSON payloads, both gone with the project and never restored from a backup (an old queue would push work removed or landed since).
- Refs: `refs/percolator/merge-queue/<entry>` keeps a submitted commit from being pruned until the entry leaves.

## A run

1. Approval present (Consent below), the remote's one push URL as approved (git pushes to every URL a remote has), the remote's default branch still the approved one; else pause `settings`.
2. Fetch the target. Unreadable: pause `remote`. The approval is read again with that commit's settings (and once more before the push): not covered any more, the entry waits for an answer.
3. The submitted commit or any commit an earlier push carried is on the target: landed.
4. Reset the worktree to the submitted commit, or make it. One git can't reset, and any `ptr-queue*` or `queue*` folder without a row (restored backup), is trashed and replaced; one a session or project works in is left alone and another folder used.
5. Rebase onto the target: commits as submitted, merges kept, `rerere` off, in a terminal's environment (signing). A conflict returns the entry (`conflict`); git stopping for another reason pauses `internalFailure`. Nothing left: landed.
6. `worktrees.setup` (copy, link, command) for every entry, earlier copies deleted first so the project's current files are used: its dependencies may have changed and hooks may need them. Failure returns (`setup`).
7. The approved command, in the login shell with `PERCOLATOR_QUEUE_BASE`, `_HEAD` and `_VERIFIED_BASE` (empty: none known) and `PERCOLATOR_QUEUE_CACHE`. Skipped when the queue remembers a pass of it (Passes below), or when the submitter verified exactly this commit with exactly this command and the rebase changed nothing; `_VERIFIED_BASE` counts for that command only too. `BASE == HEAD`: the target alone, so the command must run everything (said in the submit tool). 0 passes; 75 is tried again after 1, 5 and 15 min, then pause `couldNotRun`; 30 min with no output and no xcslot job of the worktree ends it (`stalled`); anything else returns (`verify`). What it left running is ended.
8. Push (below). It touches neither the main checkout nor a session's branch.
9. Landed: the session's worktree moves to the landed commit if it is still at the submitted one, clean, and no ignored file is in the way, so its branch counts as merged. A project-folder session is never moved by it. Then what follows a landing (Sessions below), and the project folder is looked at (Project folder below).

## Passes (#1603)

`MergeQueuePass.swift`; stored in the queue's record (`passes`: at most 50, a day old at most; unreadable: none, never an unreadable record).

- The key hashes: the command's text; the base commit; the commits of `base..head` as git stores them, without what a rebase changes (`commitContents`: ids, commit dates, signature text; whether one is signed stays); and `queueSurroundings`: macOS, the chosen and installed Xcodes or the Command Line Tools, the command's environment without a few exact names of shells and logins (`QueueSurroundings.transient`; the project's own `env` always counts), `worktrees.reuse.wipe`, the global and local `simulators.services` (#1608), `worktrees.setup` with inode, size and time of each file it copies and each entry it links. The worktree's path is in the environment, so a replaced worktree checks again. Not seen: other tools' versions, what is inside a linked folder. Hence the day.
- Taken before the setup, after it (with the very environment the command starts with) and after the command. A skip needs the first two to agree, remembering all three, each time with `HEAD` at the commit and no tracked file changed. `at` is the start of the run. Never remembered: 75, a skip on the submitter's word, the target alone.
- `claimedBase`: a run told a `_VERIFIED_BASE` may have checked less, on the submitter's word. It covers only runs told the same, or whose entry says it passed on the current base (stored with a push after the queue's own pass).
- `_VERIFIED_BASE` is never the current base: that would tell a command there is nothing to check, just when no pass holds any more. Such a retry is a whole run.
- Forgotten: its key when a run of it fails; all, and the command's `cache` with them, when the target fails alone.
- A skip still runs the setup (the `pre-push` hook may need it) and adds a line to `verify.log`.
- `cache` is made for each run, 0700. Empty variable: the target alone, `landed`, or it couldn't be made. Deleted whole (renamed to `deleted-cache-<id>` first, leftovers go with the next one), only while no command runs: a week after the last run (`pruneWorktreePools`, also when the worktree went earlier), on low space after the queues' worktrees, when the target fails alone, with the project. Freeing the worktree by hand keeps it. Not in disk usage.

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

- How work lands (ADR 0065): `landing(of:)` is what the session's project says as far as known without the network. `requireQueue` refuses a submission under another method (`LandingText.refusal`), before the target is resolved and again after its settings were read. No method and no consent: the request `asksMethod`, which is part of its id. The answer's `method` is stored by `MergeQueueHost.choseMethod` as the person's own `landing.method` in the same step that pins its trust; nil (an older app) approves the queue and stores nothing. Another method than `queue` approves nothing and is stored first, and once it applies `refreshConsent` returns every held entry (`lands(by:shares:)`); one that can't be stored, or doesn't apply (local file untrusted or tracked), returns nothing and is refused with why; `shares` returns the asking entry with the queue too, to commit `landing.method` first. A method that stops being `queue` returns what waits or is being checked at the next `refreshConsent` and drops the consent (a method that stops applying must never reopen the queue); a started push is settled.

## Sessions

- What agents are told is `LandingText`, one home: the launch hint (`McpServerLaunch.toolsHint(landing:)`), for Codex, which gets no hint, the MCP server's `instructions` through `PERCOLATOR_MCP_LANDING`; the refusal; the returned turn. Read when the agent's process starts.
- Returned: `takeReturned` starts a turn (`TurnKind.mergeQueue`) on the submitting agent, else the session's default one. In a turn, at a usage limit, draining, or its project being removed: later. Offered again after a successful turn or any of the daemon's own (idle compaction), a limit reset (before the bare "continue"), the end of a drain, a reopened agent, and at start. A turn refused by a limit marks the entry undelivered again. No agent, folder or prompt support: the person is notified once and it stays offered; an archived session's is dropped.
- The prompt (`MergeQueueText.returnedBody`): the daemon's words, then at most 8 KB of plain output between markers with a new random id, named untrusted, tag openers replaced. A rebuilt transcript shows its first bullet as the notice (`ClaudeAdapter.injectedNotice`).
- Landed, each step once also over restarts: the checkout moves; `noteLanded` sets the submitted outcome unless the session said or did something newer (an outcome reported, a prompt of the person's that got a turn (`movedOn`, stored with the entry), new work in the checkout; a hand-off reported while it was still queued is replaced) and the parent hears `reported`, else `landed`; its transcript gets, once (`announced` is stored first), the row "Landed on <branch> as <commit>" (`AgentSupervisor.post`, which loads an idle conversation first: a bare publish would hide its history, and holds a row that comes during a turn of that agent until the turn ends, in memory: only a crash loses it, #1630); `mergeQueue.landed`, read from the landed commit, runs in the queue's worktree there (a text not approved, because this landing changed it, is skipped with a notice: no failure, `skippedLanded`); Archive When Landed. A failed `landed` or a skipped archive is a notice in the transcript and on the entry, never a notification.
- Unread (#1639): the submitting turn (`AgentSupervisor.submittedTurns`; a message it read since takes it out) that ends well, with no report or `done`, sets no `unread`: it marks its entry `holdsNews`, on disk, so a restart keeps it. `change` notices an entry that holds news and is no longer `isAwaited`, `tellNews` clears the mark and sets `unread`: after a landing's `reported` (outcome set by then: one notification), a removal, or a return its session can't take. The agent's next prompted turn (a returned entry's too) and `session.markSeen` drop the mark; a turn it starts on its own (`.selfStarted`, quiet ones) keeps it. A queue paused by a problem holds nothing new; an archive's withdrawal tells nothing.
- `mergeQueue.landed` cut short by a shutdown runs again: it must bear that.
- Archive: `sessionQueued` while an entry is live, checked before every other refusal, children included; `removeFromQueue` takes it out once nothing else refuses, never a started push. An archive marks its session before it asks, a submission asks after it is stored, so one of the two sees the other.
- Archive When Landed (the person's, kept with the entry and its resubmission) archives as without `force` and skips on a hand-off, new work, anything running, a failed `landed`.

## Project folder (#1605)

`MergeQueue+Folder` keeps the main checkout at the target branch while the queue is approved and `mergeQueue.updateProjectFolder` (default on; read like the other landing settings, but no trust gate and no approval) isn't off. One `Folder` per project in memory, nothing stored: the state of the checkout is the state, so a restart or an interrupted update only means another look.

- Looked at (`checkFolder`) after a landing, at start, after a settings change or an answer, after its hook, every 15 min, and every 30 s while something runs there (git isn't started until that ended). Against the commit last fetched; only Update (`updateFolder`) fetches. Checks and updates run one after the other (`Folder.work`), beside the queue's runner: a landing never waits for them.
- Nothing is shown when the remote no longer is the approved one or was never fetched.
- Reasons, first match: `off`, `operation` (merge, rebase, cherry-pick, revert, bisect, `index.lock`; one older than 15 min is a crash's: `failed`, saying which file to delete), `otherBranch` (or none), `ownCommits`, `uncommitted` (tracked files; an untracked one may stay, submodules are neither looked at nor updated), `fileInTheWay` (untracked or ignored where the target adds one, a file for a folder too), `inUse`. `inUse` comes last so it is the only one left when the person overrides it: a turn, background task or terminal job of a session whose folder is the main checkout (not a linked worktree inside it), an xcslot build there (same), the running `post-merge` hook. Builds and editors Percolator didn't start aren't seen.
- Move: `git merge --ff-only` with the merge options that could change it turned off, hooks off, `--no-overwrite-ignore`: git checks the files again itself, so what changed since the look makes it refuse (`failed`). The environment is prepared before the look, since git moves whatever branch is checked out. At most 10 min. A daemon killed meanwhile leaves what a killed `git pull` does; the reason then says so. Before it, `Session.startHead` of the sessions there that started at the old commit moves along (`moveStarts`), else their Diff tab shows others' landings.
- `post-merge` runs after it on its own (`git hook run`, environment of a terminal, log `logs/folder/post-merge.log`, 10 min, ended at shutdown). Its failure is `hookFailure`, shown until the next move.
- Update skips `off`, and with `force` `inUse`; anything else is `invalidRequest` with the reason, `inUse` without `force` is `workRunning`.

## Wire (235-240)

`Snapshot.mergeQueues` and `mergeQueue.updated` (whole project queue, coalesced, no output but a pause's); logs only by `mergeQueue.log` (last 256 KB each). Tools: `submit`, `status`, `remove` for their own session, answered with a `MergeQueueTicket`; the rest is denied to them. `answerConsent`, `forgetConsent`, `resume`, `setArchiveWhenLanded`, `updateFolder` and changing the two commands in the person's file are the person's (in a repository file it only counts once on the target and approved there); pausing and removing only hold back and are open to every client. A project removal without `force` is `sessionBusy` while entries are in the queue; clients warn from `entries`.

What a landing did (#1607): `MergeQueueActivity` on the entry (`MergeQueueRecord.target` for the target alone) holds steps, builds and commits, written by `MergeQueue.note`. It is display only: a note never throws, never delays or fails a run, is dropped once the run is cancelled, and malformed JSON reads empty. Builds come from the build queue's timelines whose worktree is the queue's (`SlotMonitor.landingBuilds`), followed while a step runs and kept here because xcslot prunes its own. A failed build whose failed tests run again keeps `state` `failed` and gets `rerun` (244, #1615: `running`, `passed`; the second run has `rerunOf`), as xcslot says (the shim's lock and verdict, never the second run's exit). Neither its wait for a simulator nor the verdict changes the queue, so the follower reads again meanwhile (`SlotMonitor.changesUnseen`); without a verdict the failure stands. `LandingSummary.failedBuild` skips builds that passed then. `LandingSummary` is what clients get: live in `mergeQueue.log`'s answer (with `lastOutputAt`, the log file's change), and a copy in the transcript's notice (`AgentNotice.landing`), which is never rewritten: a failed `landed` adds its own.

`startedAt` on the wire is the current run's start (`runStartedAt`); the entry's own `startedAt` stays the first one.

## Upkeep

The worktree has no pool slot and doesn't count towards the pool. Removed after a week without use (`pruneWorktreePools`), by disk reclaim when idle, by the low-space monitor after all free slots. Disk usage shows it as a slot, held while the queue works. The newest 100 finished entries are kept with their logs, each cut to its last 1 MB once the landing ended (`keptLogs`, `maxKeptLogBytes`). Build priority is renewed every minute for 5 min and never replaces another checkout's. The Mac stays awake while a queue works, unless `host.keepAwake` is off.
