# Worktree pool (#748, ADR 0015)

Code: `Sessions/SessionManager+WorktreePool.swift`, `Sessions/WorktreePool.swift`; callers in `+Create` (plan/make), `SessionManager.swift` (archive, unarchive), `+Remove`, `Daemon.start`.

## State
- Names: new slots `ptr-NN` (numbered apart from `wt-NN`). Slots made as `wt-NN` are never moved: pooled, recycled, adopted and unarchive-detected (`isSlotName`) under that name until trashed, so DerivedData, simulators and session paths stay valid.
- `worktreePools[project]` = slots `{path (canonical), releasedAt?}`, lazily read from `<home>/projects/<id>/worktree-pool.json`. Held = `releasedAt == nil`. Every mutation is synchronous on the actor (read list, change, write file); no await between choosing and writing, so concurrent creates/archives/prunes never interleave a write.
- `retiredSlotPaths`: slot paths trashed/dropped this run. Never a new slot's path again until restart: the trashed copy's cleanup deletes DerivedData/simulators by original path.
- File decode (`WorktreePoolFile.load`): >1 MiB, unreadable or non-object -> empty; malformed/relative entries dropped alone; duplicates: first wins; `version` ignored on read. Reconcile rebuilds from git anyway.

## Create
1. `planWorkspace(reserve:)` (inside the per-project create slot): branch chosen (explicit: `branchExists` -> `branchExists` error; derived: suffix loop on branch only), `checkBranchNameWithGit`, then `pickSlot`: most recently released free slot that exists and no live session uses, never a git-locked one; else lowest `ptr-NN` not on disk, not registered, not in the pool, not retired. `reserve` marks it held (new slot appended held). Preview peeks (`reserve: false`).
2. Session inserted `.creating` with the slot path. Insert failure -> `unreserveSlot`.
3. `makeSlot`: recycled slot -> `resolveCommit(baseRef)` in the main checkout (failure: slot given back with its old `releasedAt`, `gitFailed`), then `recycleSlot` = `reset --hard` + `clean -fd`, `switch --discard-changes -c <branch> <sha>` / `switch --no-guess <branch>`, `reset --hard` + `clean -fd`, `deleteIgnored(wipe)`. `.existingBranch` held elsewhere -> given back, `branchCheckedOut`. Any other failure -> `trashSlot` ("Couldn't recycle"; locked meanwhile -> given back free) and a fresh `ptr-NN` (`freshOnly`) via `worktree add` with the `baseRef` name (same as legacy). Fresh add failure -> `removeOrphanedWorktree` + unreserve.
4. Recycled branches start at a sha: no upstream set (legacy `worktree add -b <b> <remote ref>` sets one).
- Wipe: `ls-files -z -o -i --exclude-standard -- <specs>` then `removeItem` per file. Never `git clean -X <spec>`: it removes a whole ignored folder holding a match (`.build/` for `*.profraw`). Nested repos (`dir/`) skipped.
- Fork `.newWorktree` goes through the same plan/make (baseRef = source HEAD sha), then `copyWorkingState`; a failed copy removes the slot (`removeOrphanedWorktree` -> `dropPoolSlot`).

## Archive (release)
- Applies when the owned workspace path is a pool slot and `worktrees.reuse` is on; `removeWorktree` ignored. Another live session in the slot -> agents stopped, nothing released (slot stays held; reconcile frees it once nobody live uses it).
- `releaseArchivedSlot`: dirty -> `workspaceDirty` unless `force` (checked before and after stopping agents/terminals); never `branchUnmerged`. `releaseSlot`: owned branch's `mergedTip` read first; `force` -> `discardChanges`; `switch --detach`. Merged -> background `WorktreeCleanup(trashed: nil, branch, verifiedTip)` deletes it; unmerged kept.
- Detach failure -> `dropPoolSlot` + `takeArchivedWorktree` (trash, merged branch only).
- After the commit: `markSlotReleased` (releasedAt = now), then `pruneSlots`.
- Reuse off + slot path -> legacy archive path (`removeWorktree` honoured), slot dropped from the pool after the commit (kept folder = the session's again).
- `slotReleased(by:)` (unarchive re-checks out; project removal skips the archived session): slot free, another live session owns it (recycled, maybe onto the same kept branch), session has no branch, or the slot's HEAD branch differs.

## Unarchive (#749)
- `recheckOutIfReleased` (before the commit, under the session's operation guard): applies when `slotReleased`, or the path has a slot name directly under the project's worktree folder, out of the pool, folder gone (pruned/trashed, maybe in an earlier run). No stored branch -> `worktreeMissing`.
- `beginProjectCreate`, `waitForWorktreeCleanups` (a merged branch's background delete must not land after the checkout; before the create slot so creates never wait on trash deletes), then the create slot. `branchExists` -> `checkOutAgain` (`+Create`) = `planWorkspace(reserve: true)` + `makeWorkspace` with `.existingBranch` (stored `baseRef` kept: still Percolator's branch) or `.newWorktree(branch: same name, baseRef: stored)`. Gone + stored `baseRef` nil (the person's branch) -> `worktreeMissing`, never made again (Percolator would own and later delete it). Pool on -> a slot like a create (most recently released free, often its own); reuse off -> per-session folder named after the branch (`freeWorktreeDirectory` suffix for a new branch). Any failure (incl. `branchCheckedOut`) -> `worktreeMissing` with the reason; the plan/make paths leave nothing behind.
- Commit: path + `.idle` in one upsert (leaving `.archived` writes at once and throws). Throws -> `undoRecheckout`: pool slot detached + `markSlotReleased` (detach failure -> `trashSlot` + `worktree prune`), per-session folder `removeOrphanedWorktree`; a made branch deleted (`-D`).
- Committed into another folder -> `AgentSupervisor.relocateConversations`: each agent's current conversation via `AgentProvider.relocateConversation` (Claude: `ClaudeTranscripts.relocate` copies `<id>.jsonl` + `<id>/` into the new cwd's project folder; `--resume` looks there; never overwrites; Codex: no-op). The transcript keeps absolute paths into the old slot (maybe another session's now): the agent sees its new cwd only from the launch.

## Prune
- `pruneSlots(project)`: free slots not live, newest first; idle (`releasedAt` older than `idleDays`) or index >= `maxFree` -> `trashSlot(onlyIfFree:)` (the list is read before the awaits; a create may reserve a slot meanwhile). Runs after each release and in `runPoolMaintenance` (Daemon `worktreePoolSweeper`: once at start, off the serving path, then daily; cancelled on stop).
- `trashSlot`: leaves the pool and is retired before any await; folder gone -> cleanup without trash; git-locked -> put back as it was (false); else `worktreeTrash.trash(label: <slot name>)`, `WorktreeCleanup(branch: nil, agentID: nil)`; rename failure -> `git worktree remove --force` in place.

## Settings, Empty Pool, counts (#750)
- Writes: `SessionManager.apply` plans the edit from the file's text in the same read (`ConfigFileEditor.apply(file:plan:)`, `WorktreePoolLimits.edits`): `reuse: <bool>` + field write -> `{enabled: <bool>, <field>: v}`; `enabled` write replaces the bool; `enabled` removal removes `reuse`; other removal no-op.
- Entries: inherited = global layer, else built-ins (true, 4, 7, `[]`); values clamped as `ResolvedWorktreeReuse` applies them (`normalized`). Non-git projects carry no pool entries.
- Prune on config change: after `updateProjectSetting` and `configFilesChanged`, when `lastConfig.worktreeReuse` `maxFree`/`idleDays` differ from the refresh's `previous` (a watcher refresh in between makes the request's a no-op; the watcher prunes). Inline, before the request answers.
- `emptyWorktreePool`: `trashFreeSlots(reason: "Emptied", refusal:)`; `notFound` unknown, or once `removingProjects` holds it (checked before each slot and before `poolCounts`, so a removed project's pool is never lazily reloaded); answers `poolCounts` (locked slots stay free).
- Counts: `setPoolSlots` (on a change) and reconcile call `schedulePoolCountsPublish`: a chained task (`poolCountsTail`) that reads the counts when it runs (newest wins) and `StateStore.setWorktreePool` (event only on change). Skipped once `worktreePools[id]` is gone (removed project). Tests: `poolCountsPublished`.

## Reconcile (startup, `Daemon.start` after `reconcile` + trash sweep, before serving)
Per git project with a readable `git worktree list`: drop slots whose folder is missing (then `worktree prune`) or that git doesn't list (folder left alone: may be a live session's work); `git status` every non-live candidate (pool slots + unknown registered slot names directly under the project's worktree folder): dirty or unreadable -> dropped/not adopted (a recycle would discard it); unknown clean one adopted; then held iff a non-archived session's workspace is the path, else free (`releasedAt` kept, or now).

## Project removal
Archived sessions whose slot was released (`slotReleased`) are skipped by `removeOwnedWorktrees`; slot paths it removes are retired; free slots are trashed whatever `removeWorktrees` says; `worktreePools[id]` dropped after the commit.

## Settings (moved from Sessions/AGENTS.md)
- Settings (#750): `ProjectSettingKey` `worktrees.reuse.enabled|maxFree|idleDays|wipe` (bool/int/int/strings), git only (`invalidRequest` otherwise, never in `userSettings`), limits Protocol `WorktreePoolRules`; entries show clamped values; a bool-form `reuse` becomes a table on write. A refresh moving `maxFree`/`idleDays` prunes (`pruneIfPoolConfigChanged`, request and watcher). `project.emptyWorktreePool` = `trashFreeSlots` (locked stay), `notFound` once a removal starts (checked per slot: never reloads a removed pool). `Project.worktreePool` counts are live (never in `project.json`, kept by `updateProject`), published only via `schedulePoolCountsPublish` (every `setPoolSlots` change + reconcile).
