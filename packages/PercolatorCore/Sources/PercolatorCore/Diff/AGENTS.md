# Diff

Read `docs/internals/diff.md` before changing scopes/bases (`DiffTarget`, session base, commits), `diff.file`/`diff.blob`/`diff.commit`, `DiffSummaries` sharing with `GitStatusService`, `IgnoreFilter`, `FSEventsWatcher`/`FileWatchGate`/`youthRescans`, or real-FSEvents tests.

- `DiffService` = only code running `git diff` for clients; read-only (no stage/discard/commit). Live `Session.git` summaries are `Git/`.
- Never let a root's Session scope feed the sidebar +/-: only the watch measured like `Session.git` shares `DiffSummaries` under the ref GitStatus asks.
- `diff.commit` and commit reads only for a sha in the session base's commit list (else `notFound`).
- `diff.blob`: never stream over `DiffBlob.maxBytes` (8 MiB); current side opened `O_NOFOLLOW_ANY`; only paths in the summary.
- Watched sessions' `diff.file`/`diff.blob` read at `Watch.base` (no per-read `rev-parse`/`merge-base`). A root session's base is HEAD's commit id, never the name.
- `SessionWatches` = one FSEvents stream per session shared by Diff and Files (`Files/AGENTS.md`). A new watch's creator awaits `FileWatchHandle.started()` before the read it guards. Every consumer treats `rescan` as re-read all (young streams send extra rescans, #659; `youthRescans: nil` only for the CLI settings-files watcher). A cancelled `started()` returns at once (#599).
- `FSEventStreamStart` never on the caller's queue/actor; `stop()` never waits for the stream's queue and must be called outside any lock `onChange` takes.
- `IgnoreFilter`: failure/timeout/exit 128 = relevant, never dropped; Files batches are NOT filtered.
- Tests: every positive real-FSEvents check goes through `FSEventsWait` (`Support/RealFSEvents.swift`) with a `RawFSEvents` witness; never a bare deadline loop. Pipeline tests use `FakeWatching.fire(path:)`.
