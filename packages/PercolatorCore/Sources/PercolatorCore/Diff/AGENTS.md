# Diff

- `DiffService` = only code running `git diff` for clients: summaries pushed (`diff` envelope, newest-only) to connections that sent `diff.subscribe`; hunks per file on request (`diff.file`). Read-only: no stage/discard/commit. Live `Session.git` summaries are `Git/` (`GitStatusService`), sharing only `DiffComputer`.
- `FileWatcher.onChange` gets `FileEvents`: changed paths + `rescan` (must-scan/dropped/root-changed). `SessionWatches` = one FSEvents stream per session shared by Diff and Files (lifecycle, polling fallback: `Files/AGENTS.md`).
