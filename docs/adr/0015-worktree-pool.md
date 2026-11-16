# 0015. Pool and reuse worktrees in stable slots

- Status: Accepted
- Issue: #748

## Context

Each worktree session gets a fresh folder named after the session (`<worktrees dir>/<Project>/743-issue`); archive offers to delete it. Build caches are keyed by the folder's absolute path: SwiftPM `.build` (manifests, module cache, PCHs) and diff-coverage's `.build/coverage`, Xcode DerivedData (workspace path hash), the per-worktree simulator, xcslot run history. xcslot history 2026-11-16: warm Core runs 1-2 min / 6-14 CPU-min; cold runs in fresh worktrees 8-13 min / 21-29 CPU-min, each fresh worktree cold twice (`.build` and `.build/coverage`). Seven fresh worktrees in 35 minutes took the queue from zero wait to 22 min average. Removal of a worktree goes through trash + background cleanup incl. its DerivedData (#606).

## Decision

Worktree folders become pool slots `<worktrees dir>/<Project>/wt-NN`, never moved or renamed; the session name lives in the UI and the branch. Archiving a session in a clean slot releases the slot to its project's pool (unmerged branch kept, merged branch deleted as today); dirty -> the existing alert, force discards the changes, then releases. New worktrees (`session.create` `.newWorktree`/`.existingBranch`, fork `.newWorktree`) take the most recently released free slot and recycle it (`switch -c <branch> <baseRef>`, `reset --hard`, `clean -fd` keeping ignored files, then the `worktrees.reuse.wipe` globs); only an empty pool creates a new slot. Unarchive checks the session's branch out into a slot, or a new branch from `baseRef` when the branch was deleted. Pool state persists per project in `<home>/projects/<id>/worktree-pool.json` (`{path, releasedAt}`), reconciled against `git worktree list` at startup. Free slots are pruned by count (`maxFree`, default 4) and idle age (`idleDays`, default 7) through the #606 trash path. On for every git project; `worktrees.reuse: false` restores per-session folders. Legacy name-derived folders are never pooled.

Rejected: renaming via `git worktree move` (every reuse cold); name-derived slot folders (name lies about content); pooling only merged worktrees (unmerged work still deletes warm folders); stashing dirty work into the pool (invisible stash pile); slot state derived from session records (age pruning depends on archived records surviving); `clean -fdx` with a keep list (each project must name its caches); reserving the slot for unarchive (bursts still create cold slots); disk-budget pruning (needs slow size accounting).

## Consequences

- A worktree folder's name says nothing about its session; tools must read the session/branch, never parse the folder name.
- Ignored files survive across sessions in a slot: stale ignored state is the project's to wipe (`worktrees.reuse.wipe`; Percolator wipes `*.profraw`) or opt out.
- An archived session no longer owns a folder; unarchive may land in a different slot. Code must not assume an archived session's stored path is still its tree.
- Disk use grows by up to `maxFree` warm slots per project; Settings shows them and offers Empty Pool (#750).
- `session.archive.removeWorktree` stays on the wire, ignored for slots.
