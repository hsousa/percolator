# 0017. The daemon reclaims disk for the checkouts it manages

- Status: Accepted; tool scope superseded by 0018
- Issue: #799

## Context

Sessions build and test in Percolator-made worktrees; nothing reclaims what that leaves. Dev Mac 2026-11-18: two projects with 5 and 4 worktree sessions held ~600 GB of rebuildable data (result folders, `.build`, DerivedData, per-worktree simulators and their caches, VM images). Archive already trashes a removed worktree and deletes its DerivedData and xcslot-registered simulators (#606); free pool slots keep ignored build output warm and are pruned by count and age (ADR 0015, which rejected disk-budget pruning for slow size accounting). Each project scripts its own pruning (this repo: `scripts/retention.sh`, `gc.sh`, #798). A shared `.percolator.json` is written by anyone who can push to the repo.

## Decision

The daemon deletes on its own only (a) leftovers whose owner is gone, inside Percolator's roots (worktrees root, worktree trash, registered project folders): DerivedData whose `WorkspacePath` no longer exists, simulators the xcslot registry ties to a removed worktree, trash remnants; and (b) paths a project declares in config `disk.disposable: [{glob, keep?, olderThanDays?}]`, applied relative to every checkout with a session (root included). A declared match is deleted only if it is relative, has no `..`, is reached without following symlinks, and `git check-ignore` reports it ignored: tracked and untracked-unignored files are never touched, so shared rules need no trust gate. A checkout is skipped while an xcslot ticket is held or queued for it or a match holds a `.running` marker with a live pid. Triggers: session archive / slot prune (the #606 chain) and low free space (global `disk.lowSpace`, default max(50 GB, 5% of the volume), `0` off, checked every 10 min and after each archive, per volume holding a worktrees root). Below the threshold after the sweep, the daemon trashes free pool slots oldest-released first across projects until above it, then notifies. Everything else is manual: `disk.reclaim {dryRun, items}` offers free slots, ignored build output + DerivedData of idle held slots, and caches of shut-down Percolator simulators. Sizes are computed only on request (`disk.usage`: background scan, progress, cached with a timestamp); triggers read volume free space, never sizes. `disk.*` are ordinary owner-only wire methods (tool scope denied), so a remote host's Disk section works from the Mac app; each daemon runs its own triggers.

Rejected: deleting only ownerless leftovers (result folders grow between clicks); clearing build output of held slots automatically (cold builds, against ADR 0015); a project cleanup command (no sizes or dry-run, arbitrary code); trust-gated or local-only rules (prompt per project / repo can't ship rules); machine-wide orphan DerivedData (other tools' data); percent-only or off-by-default threshold; periodic size scans (IO on a build Mac); a daily idle sweep; reporting runtimes, Tart images or other tools' DerivedData in v1.

## Consequences

- Only git-ignored files are ever declared-disposable; a project that wants something deleted must ignore it.
- Scripts and the daemon may prune the same folders; rules must be idempotent retention (keep newest N / older than D), never "delete all".
- Long-running writers outside xcslot mark their folder with `.running` (live pid) or risk losing it to a sweep.
- Low space costs warm free slots without a click; held slots and their build output are never touched automatically.
- New wire methods `disk.usage`, `disk.reclaim` (ProtocolVersion bump); `disk.disposable` (project layers) and `disk.lowSpace` (global) join the config schema.
