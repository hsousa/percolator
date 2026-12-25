# Git (daemon): runner, worktrees, live git summary

Read `docs/internals/git.md` before changing `ProcessRunner`, `copyWorkingState`, merged/`deleteBranch` logic, the default base or its fetch, `GitExclude`, or `GitStatusService` scheduling/gating/+- numbers.

- `Git.run` = the only git entry, but for the merge queue's `git push`, which must outlive the daemon (`../MergeQueue/AGENTS.md`) (`GIT_TERMINAL_PROMPT=0`, `GIT_OPTIONAL_LOCKS=0`, `LC_ALL=C`). Every new read-only call takes the `DiffComputer.readOnly` prefix (`WorktreeService.read`): no `index.lock`, `core.fsmonitor=false`, `core.hooksPath=/dev/null` so a planted `.git` can't run code (ADR 0007; diffs add `--no-ext-diff --no-textconv`). Mutating calls (`worktree add/remove/prune`, `branch -m/-d`, `apply`) keep hooks; `check-ref-format` stays bare (`isInvalidNameVerdict` matches `arguments.first`). Residual: clean/smudge filter drivers from a planted `.git/config` still run where git reads content.
- Base of a new worktree nobody named one for (#1342): `defaultBase` (cached refs) after `fetchDefaultBase` (5 s, `Git.unattended`, best effort: never fails a create). ONE rule: upstream of the default branch unless the local branch is ahead/diverged. Picked or configured bases are used as is, never fetched. `worktree add` is always `--no-track`.
- `WorktreeService.list` = `worktree list --porcelain -z` (git >= 2.36): split key/value at the first space only; lock/prune reasons dropped; retried when a concurrent prune deletes an entry mid-read (exit 128, #1335).
- Merged (#656): decided once (`mergedTip`); the gate's tip rides to `deleteBranch(force: false, verifiedTip:)`. Never match `branch -d`'s stderr, never decide merged twice; lookup failures lean to unmerged; never fetches. Never move the main checkout (worktree flows push `<sha>:main`); never delete a branch a worktree holds.
- `ProcessRunner`: never a blocking read on the cooperative pool or a global queue, nor a thread per read (GCD starvation, #424); pipe setup in `SpawnGate`, spawn outside it; a cancelled run returns only once its child is reaped; `terminationHandler` is the reap signal, never add `waitpid`; signal death = 128+n, never n.
- `copyWorkingState`: throws on first failure, caller removes worktree + branch (`removeOrphanedWorktree`); read-only prefix on `diff HEAD`; temp patch always removed.
- `GitExclude.ensureLocalFileExcluded` / `ensureIconExcluded` / `removeIconExclude`: LF and CRLF aware, never append twice; icon timing in `../Icons/AGENTS.md`.

## GitStatusService (#196)
- `Session.git: GitSummary?` derived, never persisted (`StateStore.save` strips it); `StateStore.setGit` is the ONLY setter, memory only, publishes only on change, ignores non-nil for archived/missing sessions.
- ONE `GitGate` shared with `DiffService` (`Daemon` passes it; `maxConcurrent` 2, per-command timeout <= 30 s); `GatedRunner` around each `DiffComputer`; `acquire` throws `CancellationError` for a cancelled waiter, leaks no slot.
- Time (debounce, poll, backoff) on the injected `clock`. One run at a time per session; no back-to-back runs. Batches pass `IgnoreFilter` (`../Diff/AGENTS.md`) first.
- Viewed sessions = `SessionVisibility.union` or a `DiffService` watch; unviewed refresh slower (`unviewedInterval`). With a `DiffSummaries` entry on the same base ref the refresh runs no diff git; +/- applied inside the store's turn (`setGit(adjust:)`) so no older value or another's branch is ever put back.
- +/- must equal the Diff tab total (`DiffComputer.base` + `summary`). Non-repo ("not a git repository") -> `git = nil`; any other failure/timeout keeps the last value.
- Opt-in: `Daemon(gitStatus:)` defaults false; executable uses `GitStatusSwitch.isEnabled()` (DEBUG off with `PERCOLATOR_GIT_STATUS=0`, set by `TestDaemon`).
- `start()` returns at once (never delays hello). Project removal: `forget(ids)` cancels watches, `DiffService.forget` ends streams.
