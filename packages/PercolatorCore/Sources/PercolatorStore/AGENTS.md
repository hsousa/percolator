# PercolatorStore (daemon database, ADR 0026)

The only GRDB importer (`internal import GRDB`); no Percolator types (ids are wire `"host:local"` strings, payloads `Data`). Public API never shows a GRDB type; a public type holding one is a `final class` (a struct field would load GRDB into importers, #998).

- Conversations: read `docs/internals/conversation-store.md` before changing schema, open/recovery or backups.
- Migrations (`Schema.migrator`): ids `"<n>-<name>"`, append only (never edited, renamed, removed), tables named literally. Parallel branches each append their own; on merge keep both, renumber the one not yet on `main`. Unknown migration (newer daemon) throws `newerSchema` before any write: every store runs memory-only, never writes. A payload change older daemons can't read needs a migration; additive optional fields don't.
- One `DaemonDatabase` per daemon (`DaemonDatabaseOpening` in Core, shared by every store): never a second pool on the file. Every connection uses `DaemonDatabase.waiting` (waits 5 s for a lock, #1515); `Daemon.stop` closes it before the home lock goes, after its last writer.
- File, WAL companions, copies 0600; `backups/` 0700.
- JSON payload per entity is the only truth; columns only for what is queried; never a version field. Upserts `INSERT … ON CONFLICT(id) DO UPDATE`, never `INSERT OR REPLACE` (deletes first, which cascades). Writes that belong together share ONE `write { tx in … }`: all commit or none.
- Core stores encode/decode payloads, call `write` synchronously from their actor's own serial queue (never the cooperative pool; exception: the backup loop's age-out on `BlockingIO`); undecodable rows skipped and left in place.
- No readable database (nil or failed load): the Core store writes nothing (a replace would erase unread rows) and fails closed: no pairing, no account create.
- Restored backup loses `device` rows, project trust (`trustedConfigHash`, `trustedLocalHash`, `trustedClaudeFiles`, `trustedPanels`), `panelImageHost` rows, `promptQueue` `resume`, the whole merge queue: a revocation must not return. A new access-granting table/field joins `forgetRevocableRows`.
- A new table needs: migration, row methods + tests (`StateTablesTests` shape), Core store crash/transaction test, old files deleted at load.
- Read `docs/internals/store.md` before adding an entity/typed table, agent-log table or changing what stays a file.
