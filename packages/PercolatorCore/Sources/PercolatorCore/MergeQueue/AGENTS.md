# Merge queue (daemon): lands sessions' branches one at a time (ADR 0061, #1590, #1591)

Read `docs/internals/merge-queue.md` before changing the order of a run's steps, what pauses or returns, push settling, recovery, places in the queue, the worktree, consent, or what a return or a landing does to a session.

This code pushes to people's main branches:
- Never a force, `+` refspec or second ref: `WorktreeService.pushArguments` is the ONE push. Never move or check out the main checkout; submissions from a checkout on the target branch are refused.
- Nothing is checked or pushed without `approval(_:)` (the stored consent: remote + its ONE push URL + branch + command), read again right before the push. Between that last look and the stored intent (`update` to `.pushing`) only the remote's URL is read, and `update` throws once the run was cancelled. Keep it so: a removal, pause or resubmission that answered "done" must never be followed by a push.
- Intent before effect: `.pushing`, `attempted` and `base` are on disk before git starts; git starts suspended and runs only once its process id is stored. A push counts as landed only when a commit in `attempted` is on the fetched target, never by its exit code.
- The push is NOT in the `ProcessGroupRegistry` (shutdown and the ledger would kill it), writes to a file, never a pipe. Setup and verify commands ARE registered.
- Every entry change goes through `change`/`update` (disk first, then memory). Whoever takes a running entry back changes its state and cancels its run in the same actor turn.
- `resetDetached` discards everything: only after `isLinkedWorktree` with no session or project working there, and only in the project's folder under `mergeQueueRoot` (the stored path is not trusted). A removed worktree's path is not reused this run (`retiredCheckouts`).
- `moveToLanded` moves a session only from exactly the submitted commit, clean, by compare-and-swap; an ignored file in the way keeps it where it is (git would overwrite it).
- A failure that may be the target's own (`mayBeTarget`) of two different sessions in a row checks the target alone before the second is told; `BASE == HEAD` means that run.
- `MergeQueueStore`: rows are untrusted (ids name files and refs, commits go to git): `isUsable`. An unreadable record keeps that queue off (it may hold a pause). New fields optional; a new state makes older daemons skip the entry.
- The queue never waits for a session's operation guard while its project is being removed (`waitForOperation(on:unlessRemoving:)`): the removal holds them all and waits for the queue.
- Time on the injected `clock`; default `SuspendingClock` (sleep never counts as a stall). `now` only for stored dates and the idle week.
- `SessionManager` keeps the queue weakly through `MergeQueueLink`: `Daemon` holds it. `MergeQueueHost.approvalOverride` is for engine tests only, never set by the daemon.
- Consent (`+Consent`): stored in the queue's record (gone with the project and on a restore). An uncovered submission is a waiting entry with `awaitsConsent`, never picked. The request's id is a hash of exactly what is shown; an answer to another id is `notFound`. Trusted `mergeQueue.verify` goes before the approved command; both config keys are read from the main checkout only. Answer, withdraw, resume and Archive When Landed are `PersonOnly` `.answer` and denied to tools: no new route may reach them.
- Command and git output is untrusted: out only through `MergeQueueText` (`plain`, `line`, `end`), into a prompt only fenced (`returnedBody`). Linear time: output lines can be huge.
- What follows a landing is stored step by step (`reported`, `ranLanded`, `unsettled`); a new step needs its own mark so a restart repeats nothing.
- Tests: `Tests/PercolatorCoreTests/MergeQueue/` with `MergeQueueRig` (`unapproved()` + `connected()` = the daemon's own host; real git, a local bare remote, `ManualClock`), never a real remote. `waitUntilIdle` can't be cancelled: open every `hold` gate first.
