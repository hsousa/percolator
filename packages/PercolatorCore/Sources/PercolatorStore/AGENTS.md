# PercolatorStore (daemon database, ADR 0026)

The only GRDB importer (`internal import GRDB`); no Percolator types (ids are wire `"host:local"` strings, payloads `Data`). Public API never shows a GRDB type; a public type holding one is a `final class` (a struct field would load GRDB into importers, #998).

- Conversations: read `docs/internals/conversation-store.md` before changing schema, open/recovery or backups.
- Migrations (`Schema.migrator`): ids `"<n>-<name>"`, append only (never edited, renamed, removed), tables named literally. Parallel branches each append their own; on merge keep both, renumber the one not yet on `main`. A file with an unknown migration (newer daemon) throws `newerSchema` before any write: every store runs without the database (memory only, never writes). A payload change older daemons can't read needs a migration; additive optional fields don't.
- One `DaemonDatabase` per daemon (`DaemonDatabaseOpening` in Core, shared by every store): never a second pool on the file in the daemon.
- File, WAL companions and copies 0600, `backups/` 0700.

## Tables: JSON per entity, the payload the only truth; columns only for what is queried; never a version field
- `EntityTable` (#1003) = generic `(owner, id, json)`: accounts (+retired ids, defaults), paired devices, host cache, remembered projects, browser grants, worktree slots, trusted-file lists. Values coerced on read: the owning Core store validates every row and drops a bad one alone. New one = `EntityTable` case + its own migration.
- Typed tables (#1001, `StateTables.swift`): `project`, `session` (`projectID` -> `project` `ON DELETE CASCADE`), `sidebar`. Owner ids as columns with a cascading FK when deleting the owner must delete the rows. Row methods = `extension DaemonTransaction` in the store's own file: `upsertX` (`INSERT … ON CONFLICT(id) DO UPDATE`, never `INSERT OR REPLACE`: a replace deletes first, which cascades), `deleteX`, readers.
- Agent logs (#1002, `AgentLogTables.swift`): `promptQueue`, `taskLog`, one row per agent, `sessionID` -> `session` cascade (a write for an unstored session throws).
- Writes that belong together share ONE `DaemonDatabase.write { tx in … }` (typed tables and `tx.entities` (`EntityWriter`) alike): all commit or none. Reads: `read { tx in … }` (snapshot). `writeEntities` = a write of entity rows only.
- Callers (Core stores) encode/decode payloads, own memory and publishing, call `write` synchronously from their actor's own serial queue (never the cooperative pool). A row that doesn't decode is skipped and left in place; a payload whose ids disagree with its row is skipped.
- A Core store without a readable database writes nothing (nil, or after a failed load: a replace would erase unread rows) and fails closed: no pairing, no account create, grants held for the run.
- A restored backup loses `device` rows, non-Deny `browserGrant` rows and `rememberedProject`/`project` trust hashes (a revocation must not return); `promptQueue` rows lose `resume` (nothing restored sends itself). A new table or field granting access joins that list (`forgetRevocableRows`). `StateStore` sweeps no project folder after a recovery.
- Stays a file: `host.json` (`HostIdentity`), `remote/host.key`, account directories, trusted-file copies, blobs, project folders (scrollback, attachments, `continuing/` marks).
- A new table needs: migration, row methods + tests here (`StateTablesTests` shape: upsert in place, cascade, rollback, reopen), the Core store's crash/transaction test, its old files deleted at load. Core test helpers: `StateRows`, `TestDatabase`.
