# 0080. Idle sessions lose their build output, and all of it has a limit

- Status: Accepted
- Issue: #1739, follows #799 (amends 0015, 0017)

## Context

ADR 0017 never clears the build output of a held slot by itself, so it stays warm (ADR 0015). Dev Mac 2027-01-01: 10 of 17 worktrees belonged to idle sessions, one since 2026-12-07, and held 268 GB. A fully built worktree of this repo is ~45 GB (`.build` per package, coverage, UI test VM, DerivedData). Coverage builds alone, a second full build beside the plain one, passed 100 GB. A chat that never builds holds as much: its recycled slot came with the previous session's output.

## Decision

Once every live session of a worktree Percolator made has been idle for `disk.idleBuildHours` (global, default 24, `0` off; checked hourly), the daemon deletes its build output: git-ignored SwiftPM scratch folders (`.build` with a `workspace-state.json`, up to two folders down), `.build/*/DerivedData`, and its Xcode DerivedData. Under low space one idle hour is enough, longest idle first, after free slots and before merge queue worktrees. Idle = no turn, task or terminal program, and no activity; a folder changed within the limit, or an xcslot ticket in the worktree, keeps it.

A second build, a SwiftPM scratch folder directly inside a `.build` (`.build/coverage`), goes once unused for 12 hours, in free slots too and whatever the session's last activity, as long as nothing runs there. Built in, not a `disk.disposable` rule: those count whole days. `idleBuildHours` `0` turns it off as well.

`disk.buildLimit` (GB, global, `0` off) caps the build output of all worktrees Percolator made, held and free, per volume. Unset = one eighth of the volume, at least 50 GB. Past it, after the hourly sweep, the folders unused the longest go first, one by one across projects, until it fits. Folders used within the hour, sessions active within it, and worktrees with an xcslot ticket keep theirs, so work in progress may pass the limit.

Rejected: deleting the coverage build after every run (measuring again the same day compiles from scratch); clearing when a session's work lands (the next session reuses that worktree warm, ADR 0015); a fixed limit (wrong for a 256 GB and for an 8 TB disk); archiving idle sessions (the person's call); every ignored file (`.env`, local config); wiping output when a slot is recycled (a cold build for every session that does build); a project-declared list (nothing would go until each project wrote one).

## Consequences

- The first build after a day away is a cold one, and so is the first after the limit took that folder. A replay of 32 days on the dev Mac (2 TB, limit 250 GB): build output averaged 203-222 GB instead of 303-371, peaked at 278-300 instead of 527-610, for 21-28 more minutes of building a day.
- Results kept inside a package's own `.build` go with it: keep what matters elsewhere. A plain `.build` folder without SwiftPM's state stays.
- An app still running from an idle session's DerivedData loses its files: a new way to run something from a checkout must count as activity in `SessionManager.isIdle`.
- A build folder on `worktrees.setup.copy` or `link` is one the project needs: it stays and doesn't count.
- A project's own folder and adopted worktrees are never cleared, nor counted in the limit.
