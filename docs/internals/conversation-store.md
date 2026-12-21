# Conversation store

ADR 0026 (one daemon database), ADR 0028 (schema). Code: `PercolatorStore` (`DaemonDatabase`, `Schema`, `ConversationStore`, `ConversationSearch`, `DatabaseMaintenance`), Core `Agents/Conversations/` (`ConversationRecorder`, `ConversationLog` (+`Search`), `ConversationRows`).

## Invariants

- Only `ConversationLog` writes conversation rows; only `ConversationHub.publish` feeds it (recorder under the hub lock): seeded/prepended history never reaches the store. New conversation content must publish through the hub.
- Positions and conversation ids are fixed at insert; a row is rewritten only until its turn's flush.
- Fork copies and deletes call `ConversationLog.sync` first. Deletes only on `removeProject`, a removed `.creating` session and a fork whose insert failed; archive and clear keep rows. A new path deleting agents' history must call `deleteConversations`.
- Store failures never fail agent work: one warning notice per agent per daemon run.
- Tool output is cut once, at the provider (`ProviderText.toolResult`); never again for the store.

- Every target that loads `PercolatorStore` (Core, `percolatord`, Core's tests) builds with `MemberImportVisibility`: GRDB loads transitively despite `internal import` (non-resilient package), and without SE-0444 its extension members win overloads silently (`[String]().joined(separator:)` became GRDB `SQL`) and its operators stall type-checking.

## Files

- `<home>/daemon.sqlite` (+ `-wal`, `-shm`), WAL `DatabasePool`.
- `<home>/backups/daemon-YYYY-MM-DD.sqlite` (UTC day): one per day, newest 3 kept (`BackupRotation.keep`). The log's backup loop checks every hour (injected clock) and backs up when today has none (`VACUUM INTO` `<name>.partial` on a reader via `BlockingIO`, `integrity_check` on the copy, then renamed to its day's name; a bad copy is deleted, leftover `.partial` files go before the next backup: a copy an exit cut short never counts as the day's).
- `<home>/backups/corrupt-<stamp>.sqlite`: a file that failed `PRAGMA quick_check` at open, moved aside, never deleted automatically.

## Open (`DaemonDatabase.openRecovering`)

1. Existing file fails `quick_check` (not `integrity_check`: minutes on a multi-GB history), or opening it fails with `SQLITE_CORRUPT`/`SQLITE_NOTADB` -> the newest backup passing `integrity_check` is copied to `<db>.restoring`, scrubbed (`device` rows, `rememberedProject` trust hashes, `promptQueue` `resume`) and renamed `<db>.restored`; only then the damaged file moves to `corrupt-<stamp>` with its companions (the check opens it read-write, so a damaged file's WAL may already be reset: only the main file is kept as found; a read-only open would need the `-shm` a clean close deletes) and the copy takes its place (`.restored`), else a new empty file (`.startedEmpty`). A failed staging throws with the damaged file in place (retried next start); no database but a `.restored` + a `corrupt-*` = exit between the moves, finished at open. Any other open error (permissions, lock, fd limit, full disk) throws: the daemon runs without a database, file untouched. `Daemon` runs the open on `BlockingIO`.
2. Migrations: an applied id this build doesn't know -> `newerSchema`: the daemon runs without a database (file untouched).
3. `Daemon` opens it once (`DaemonDatabaseOpening`, never throws) and shares it with `StateStore` (#1001: memory only without it); clients get `Snapshot.databaseProblem` (216, #1515; also `unreadable`: project rows, none decodes; `startedEmpty` is kept across restarts by `backups/started-empty` until an open finds a project) and show it instead of an empty list; `ConversationLog(opened:)`: no database or a recovery -> a `problem` text said once per agent (warning `AgentNotice`, published into the hub, so a restored database saves it like any notice).

## Schema (migrations `1-conversations`, `6-compact-conversations`)

- `conversation(id TEXT PK, agentID, sessionID, projectID, provider, providerConversationID?, parentID? -> conversation ON DELETE SET NULL, cutPosition?, startedAt, endedAt?, info?)`; `info` = the last `AgentSessionInfo` JSON. `info` (#869) and the search index (#870) were edited into migration 1 in place, before any database was in use (the epic ships as one): a dev `daemon.sqlite` from before needs deleting once. Later changes are new migrations. Unique `(provider, providerConversationID)` when set (a clash is ignored: `UPDATE OR IGNORE`); unique open conversation per agent (`endedAt IS NULL`).
- `item(id INTEGER PK, conversationID -> CASCADE, position, seq, kind, time?, messageID?, text?, toolNames?, toolInputs?, payload)`, unique `(conversationID, position)`.
- `toolResult(id INTEGER PK, conversationID -> CASCADE, toolUseID, seq, isError, payload, time?)`, unique `(conversationID, toolUseID)`; `time` = when written (the log's clock), nil once aged out; partial index on it.
- `blob(sha256 PK, mime, data)`; `blobRef(resultID -> toolResult CASCADE, sha256 -> blob)`. A blob goes when no ref is left (checked on conversation deletes and on a result rewrite that drops one).
- `payload` (both tables) is stored raw DEFLATE (`PayloadCoding`, `NSData` `.zlib`); `ConversationStore` deflates on write and inflates on read, callers see plain JSON; bytes that don't inflate read as empty (row skipped as undecodable, left in place). Byte budgets count plain bytes. Fork copies the stored bytes.
- `payload` = `ConversationItem` JSON (`PercolatorJSON`, sorted keys) / `ConversationRows.ResultPayload` (`ToolResult` without image bytes + `images: [{sha256, mimeType, width, height}]`). Everything else is derived, rebuildable from payloads (`ConversationLog.rebuildSearchIndex`, `user`/`assistant` rows only).
- `seq` is per conversation, across items and results (daemon order); first seq 0; kept on rewrite and in fork copies.
- Integer row ids are rowid aliases: `VACUUM` keeps them.
- Migration 6 (#1278): recomputes `item.toolInputs` in SQL from the payload (tool-use input text values of 1-200 characters; the update trigger reindexes), drops `toolResult.text` (a second copy of the output, never read), adds `time` (newest item time with a lower seq, else the conversation's start), deflates every payload, and narrows `search_update` to `UPDATE OF kind, text, toolNames, toolInputs` (a payload-only rewrite never reindexes). Every `DaemonDatabase.open`, after migrations, vacuums when at least `vacuumFreeShare` (25%) of pages are free (FTS `optimize`, `VACUUM`, WAL checkpoint): so a vacuum an exit cut short runs next open; best effort, a failure (full disk) leaves the open working. Measured on a 385 MB / 8-day release copy: 144 MB.

## Write rule (`ConversationRecorder`)

- Folds the agent's events since its last flush into its own `Conversation` (not the hub's, which holds seeded history). Slots = item indexes in that fold.
- Ops are yielded inside the recorder's `turns` lock (also by `finish`/`finishAll`, which aren't under the hub lock): a flush and a late event keep their order.
- After each event: slots touched (assistant message by id, appended items) are dirty. When the item count grows, every dirty slot but the newest is emitted (`.items`); turn end / exit flush all and reset; `.conversationCleared` flushes then `.end`; `ConversationHub.remove` (archive/forget) and `finishAll` (shutdown) flush.
- `.toolResult` -> its row at once; `.sessionStarted` -> provider id (non-empty, unvalidated: a bad one is overwritten by the next start) and `info`.
- `ConversationLog` maps slots to positions (`nextPosition` = max + 1 read at the agent's first write this run), clears the map on `.flush`, sets `endedAt` on `.end` (also for a conversation opened before a restart).
- Owner lookup (`ConversationLog.owners(in:)`): the session holding the agent; none -> the op is dropped.
- A dispatched queued prompt's row (`Op.prompt`, #1002) is written at once, in one `DaemonDatabase.write` with its removal from `promptQueue`.

## Fork

`SessionManager.forkSession` before the fork's insert (a prompt sent the moment the fork appears must find its open conversation; a failed insert deletes the session's rows): `ConversationLog.fork` finds the newest item with the reply's `messageID` among the source agent's conversations, cuts at the first `turnResult`/`processExit` at or after it or the item before the next top-level `.user` (`parentToolUseID == nil`), whichever is first (neither: the last item), and copies items with `position <= cut` plus results with `seq < cut item's seq` (blob refs too) into a new open conversation (parent + cut, the fork's provider id). Not found -> an empty open conversation with the provider id.

## Search (#870, `history.search`)

- `search` = FTS5 `trigram remove_diacritics 1` (substrings inside identifiers; terms need 3 characters), contentless with `contentless_delete=1`, rowid = `item.id`, columns `text`, `toolNames`, `toolInputs`. Triggers on `item` insert/update/delete keep it (rewrites, fork copies, cascades), for `user`/`assistant` rows with a non-null column.
- What is searchable is decided by `ConversationRows.searchColumns`: top-level prompts, reply text, tool names, the string values of tool inputs of at most `maxIndexedInputLength` (200) Unicode scalars (paths, commands, patterns; never file bodies); nil for subagent items. Tool output, notices and results are never indexed. A change there needs the migration that adds it to rebuild the index.
- Query: whitespace/control-separated terms, each a quoted FTS5 string (no query syntax), ANDed; 1-2 character terms only filter (`instr`, ASCII case), alone they match nothing. Order `bm25(10, 4, 1)`, then newest. Cursor `<offset>.<newest item id of page 1>`: newer rows are left out, but they still shift bm25 statistics, so a later page can repeat or miss a hit (clients drop repeats by conversation + position). Fork copies are separate hits; archived and cleared conversations are searched.
- Hit `position` = ordinal (as in Reads); `current` false (cleared conversation) = `agent.history` can't page it. Role `tool` = no long term in the reply's own text. Snippet <= 160 characters on one line, ranges UTF-16.
- `ConversationLog.search` syncs, then reads on `HistorySearcher` (never on the log actor): one search at a time, so searches can't take every pool reader (default 5) the log's synchronous reads need. The newest item of a running turn isn't written yet. No database -> `invalidRequest`. No topic gate; each host searches its own store. Tools: `RequestHandler.toolHistory` (ADR 0037) before `allows`: `agent.historyAccess` `host` = everything, `project` = forced to / checked against the caller's project (a read checks the found conversation's owner), `off` = `permissionDenied`; another host's id = denied. Hits and pages carry `sessionName`/`projectName`/`archived` (`RequestHandler.named`, person and tool).

## Read (#1150, `history.read`)
- `HistoryReader` (`ConversationLog+Read.swift`): resolves `conversationID` (must match a given agent/session), else the agent's open conversation, else its last, else the session's newest by `startedAt`. Positions = ordinals; `total` = row count. Rendered: top-level prompts, replies (text + tool calls, input as sorted compact JSON, result from `toolResult` rows), notices; skipped (still covered): subagent items, `turnResult`, `processExit`, unreadable rows. `limit` counts entries; `latest`/`before` fill newest-first, `after` oldest-first; `around p`: `p`'s entry always, then later ones up to `limit - limit/2`, earlier ones newest-first with the rest of count and budget. Caps: text 8000 chars, tool input 300, result 1000 (`…`, `omittedBytes` UTF-8), page 24 KiB (first entry always). `earlier` = first covered ordinal (pass as `before`), `later` = last covered (pass as `after`). Runs on `HistorySearcher`.

## Reads (#869)

- History is served from the store only (`docs/internals/agents.md` windows and loads); providers' own files are read for fork and resume, never for history.
- Reads count by ordinal (rows below a row by position, 0 up), never by position: positions can have gaps (a lost write), ordinals can't, and they are the hub's absolute indices. `ConversationStore.items(of:beforeOrdinal:maxBytes:maxCount:)`: newest rows below ordinal `before` + the first one's ordinal, oldest first, payload bytes within `maxBytes` (the newest row always); `items(of:kind:beforeOrdinal:after:limit:)`: one kind's rows in position chunks (touched paths). Results by tool-use id (chunks of 500). `ConversationLog.recent` syncs first; `page` doesn't (rows below a seed are already written). `lastTurnResult`: newest `turnResult` row of the open conversation.
- Fork copies `info` with the rows. Turn results carry `endedAt`/`cacheTTL` (wire 147); no TurnLog.

## Tool output cut

`ProviderText.toolOutput`: past `ToolResult.maxContentLength` (32 768) characters, head 16 384 + `\n… [N bytes omitted] …\n` + tail 16 384; `ToolResult.omittedBytes` = N (UTF-8 bytes, protocol 143). Claude and Codex results both go through `ProviderText.toolResult`.

## Retention (#1278)

`ConversationLog.maintain` (the backup loop's hourly pass, before the backup) ages out tool results with `time` older than `toolOutputRetention` (30 days): `ConversationStore.ageOutToolResults` (chunks of 200, one transaction each; stops between chunks once `shutdown` sets the loop's stop flag, and a stopping pass takes no backup) rewrites the payload via `ConversationRows.agedOut` (content = `agedOutText`, no pictures, `truncated`/`omittedBytes` cleared; `isError`, question answers kept), sets `time` nil, drops its blob refs and orphaned blobs. A payload that doesn't decode stays (offered again). A later rewrite of the result starts its time over. Items (prompts, replies, tool calls) are never aged. An age-out failure is logged and never stops the backup.

## Disk usage

`disk.usage` (project scan) carries `databaseBytes` (file + WAL + shm, allocated) and `databaseBackupBytes` (the backup folder, damaged files included); never in `disk.reclaim`.
