# PercolatorStore internals

Verbatim detail moved from PercolatorStore/AGENTS.md.

- `EntityTable` (#1003) = generic `(owner, id, json)`: accounts (+retired ids, defaults), paired devices, host cache, remembered projects, worktree slots, trusted-file lists. Values coerced on read: the owning Core store validates every row and drops a bad one alone. New one = `EntityTable` case + its own migration.
- Typed tables (#1001, `StateTables.swift`): `project`, `session` (`projectID` -> `project` `ON DELETE CASCADE`), `sidebar`. Owner ids as columns with a cascading FK when deleting the owner must delete the rows. Row methods = `extension DaemonTransaction` in the store's own file: `upsertX` (`INSERT … ON CONFLICT(id) DO UPDATE`, never `INSERT OR REPLACE`: a replace deletes first, which cascades), `deleteX`, readers.
- Agent logs (#1002, `AgentLogTables.swift`): `promptQueue`, `taskLog`, `agentNote` (#758, `AgentNoteLog`), one row per agent, `sessionID` -> `session` cascade (a write for an unstored session throws).
- Writes that belong together share ONE `DaemonDatabase.write { tx in … }` (typed tables and `tx.entities` (`EntityWriter`) alike): all commit or none. Reads: `read { tx in … }` (snapshot). `writeEntities` = a write of entity rows only.
- Callers (Core stores) encode/decode payloads, own memory and publishing, call `write` synchronously from their actor's own serial queue (never the cooperative pool). A row that doesn't decode is skipped and left in place; a payload whose ids disagree with its row is skipped.
- A Core store without a readable database writes nothing (nil, or after a failed load: a replace would erase unread rows) and fails closed: no pairing, no account create.
- A restored backup loses `device` rows and `rememberedProject`/`project` trust (`trustedConfigHash`, `trustedLocalHash`, `trustedClaudeFiles`) (a revocation must not return); `promptQueue` rows lose `resume` (nothing restored sends itself). A new table or field granting access joins that list (`forgetRevocableRows`). `StateStore` sweeps no project folder after a recovery.
- Stays a file: `host.json` (`HostIdentity`; a new Debug id ends in `-dev`), `remote/host.key`, account directories, trusted-file copies, blobs, project folders (scrollback, attachments, `continuing/` marks).
- A new table needs: migration, row methods + tests here (`StateTablesTests` shape: upsert in place, cascade, rollback, reopen), the Core store's crash/transaction test, its old files deleted at load. Core test helpers: `StateRows`, `TestDatabase`.
