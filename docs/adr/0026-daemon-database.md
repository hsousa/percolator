# 0026. One daemon database (SQLite via GRDB); conversations written from the live stream only; no terminal hand-off

- Status: Accepted
- Issue: #890 (supersedes 0019)

## Context

- 0019 chose a Percolator-owned conversation store fed by the live stream plus tail ingest of provider files, with a first-launch backfill. Tail ingest, live/file dedupe and backfill were most of its cost and risk (#890).
- Tail ingest exists only because of terminal hand-off: the person continues an agent in the provider's own TUI (`claude`/`codex resume`) and the daemon mirrors the file back. Hand-off is unused; other apps of this kind ship without it.
- Measured 2026-11-26: 5.8 GB of Claude transcripts on the dev Mac (all Claude use); a plain `grep -rlF` over them took 113 s. A scan of provider files at query time is not viable; tool outputs are most of the bytes.
- Daemon state lives in ~15 hand-rolled JSON stores (`StateStore`, `TurnLog`, `TaskLog`, prompt queue logs, `AccountStore`, `DeviceStore`, `HostCacheStore`, `RememberedProjects`, ...): each file is written atomically, but there is no transaction across them, each has its own version and lossy decode, and none can be queried.
- The person accepts a clean slate: the store ships in one batch, then a fresh daemon + client start with no migrated sessions. No import of existing provider history.
- System SQLite (3.54 on macOS 27) is built with FTS5. Only the daemon (Mac) opens the database; iOS never does.

## Decision

The daemon owns one SQLite database under `PercolatorHome`, accessed through GRDB in its own SwiftPM target (`PercolatorStore`, the only module that imports GRDB; Core depends on it). This is a second exception to "third-party only in PercolatorUI": GRDB supplies the writer + concurrent readers (WAL pool), the migrator, Codable records and FTS5. Schema changes go through numbered migrations; a daemon refuses a database whose migrations it does not know (runs without it, never writes). Conversations are its first tables; the other daemon stores move into it later, one per issue, as JSON-per-entity tables first (columns only for what is queried).

Conversation rows are written only from the live stream (one row per completed `ConversationItem`, one per tool result), in daemon order, ids and positions fixed at insert. The JSON payload is the only source of truth per row; extracted columns and the FTS5 index are derived from it and may be dropped and rebuilt by a migration at any time. Tool result text is stored truncated (head + tail, size set in #868) with an omitted-bytes count; it is not indexed. Subagent text, notices and placeholders are not indexed. Provider files are read only by the CLI to resume; the daemon never ingests them. Fork copies rows up to the cut into the new conversation and records its parent.

Terminal hand-off is removed: no `terminalProgram`/`terminalHandoff`, no history mirror, no transcript tail. A conversation resumed by the person in their own terminal is invisible to Percolator.

Rejected: tail ingest + backfill (0019; only needed for hand-off and old history, both dropped); raw `libsqlite3` wrapper (fine for one table, but the database becomes all daemon state, and pooling, busy handling and migrations are where hand-rolled bugs live); SwiftData / Core Data (no full-text search, main-actor and non-`Sendable` contexts fight a headless Swift 6 daemon, opaque store); JSON file per conversation with scan search (fails at the measured size); scan of provider files on query (113 s).

## Consequences

- History is unbounded, survives provider cleanup and is provider-neutral; a new provider only emits live rows (no history rebuild, mirror or paging code). Unlocks search, an agent tool over past sessions, mixed-provider transcripts (#900), stable row deep links, stats and export.
- Gone with the old history path: `rebuildHistory`, `rebuildRecentHistory`, `OlderHistory` byte ranges and their per-provider readers (#869 deletes them).
- Truncated tool output is final once the provider deletes its files: the transcript shows the cut with its size.
- The database is the only copy of history: daily `VACUUM INTO` backup with rotation and an integrity check at open; reported in Disk usage, never disposable; forget paths delete its rows.
- Payload format changes need real migrations; derived columns and FTS do not. Persisted payloads follow the wire rule (new fields optional, unknown cases decode to `.unrecognized`).
- `PercolatorStore` + GRDB enter the layering rules (`LayeringGuardTests`) and root AGENTS.md when the target lands. If the GRDB spike fails (FTS5 on system SQLite, zero warnings in Swift 6 mode, lint), a new ADR replaces GRDB with a thin `libsqlite3` wrapper; the rest stands.
