# Diff

- `DiffService` = only code running `git diff` for clients: summaries pushed (`diff` envelope, newest-only) to connections that sent `diff.subscribe`; hunks per file on request (`diff.file`). Read-only: no stage/discard/commit. Live `Session.git` summaries are `Git/` (`GitStatusService`), sharing only `DiffComputer`.
- `FileWatcher.onChange` gets `FileEvents`: changed paths + `rescan` (must-scan/dropped/root-changed). `SessionWatches` = one FSEvents stream per session shared by Diff and Files (lifecycle, polling fallback: `Files/AGENTS.md`).
- `FSEventsWatcher`: `FSEventStreamStart` (blocking fseventsd call) runs on the stream's queue, never the caller's (actors, #563); `stop()` runs on that queue (waits for an in-flight start). A new watch's creator awaits `FileWatchHandle.started()` (`SessionWatches.ready` for Diff/Files) before the read it guards, so no change falls in between.
- Tests: fseventsd can drop a change outright under load (no drop flag, #563): real-FSEvents tests repeat the change until a callback; pipeline tests use `FakeWatching.fire(path:)` (applies `isRelevant`).
