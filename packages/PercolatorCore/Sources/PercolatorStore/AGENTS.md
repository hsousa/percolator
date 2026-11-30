# PercolatorStore (daemon database, ADR 0026)

- Conversations: read `docs/internals/conversation-store.md` before changing schema, open/recovery or backups.
- Migrations: append only, tables named literally; a new table = `EntityTable` case + its own migration.
- `EntityTable` = JSON-per-entity `(owner, id, json)`; columns only for what is queried. Values are coerced on read: the owning Core store validates every row and drops a bad one alone. Holds: accounts (+retired ids, defaults), paired devices, host cache, remembered projects, browser grants, worktree slots, trusted-file lists.
- A Core store without a readable database writes nothing (nil, or after a failed load: a replace would erase unread rows) and fails closed: no pairing, no account create, grants held for the run.
- File, WAL companions and copies 0600, `backups/` 0700.
- A restored backup loses `device` rows, non-Deny `browserGrant` rows and `rememberedProject` trust hashes (a revocation must not return). A new table or field granting access joins that list (`forgetRevocableRows`).
- Stays a file: `host.json` (`HostIdentity`: ids and pairings depend on it, must hold without the database), `remote/host.key`, account directories, trusted-file copies, blobs.
