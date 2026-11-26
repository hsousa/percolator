# 0019. Percolator owns a conversation store; history and search read it

- Status: Superseded by 0026
- Issue: #862 (decided in #730)

## Context

- The daemon rebuilds each agent's history from the provider's own files (Claude jsonl, Codex rollouts) on every load, capped by `AgentProvider.historyByteBudget`: older history never reaches a client.
- Providers delete their files on their own schedule (Claude `cleanupPeriodDays`, 30 days by default); once gone, Percolator can neither show nor search that conversation.
- Clients hold only the newest rows of subscribed agents, so app-wide transcript search (#730, the ⌘K palette) needs a daemon-side index over every conversation.
- No SQLite in the repo so far; third-party dependencies are restricted to PercolatorUI and the Mac app.

## Decision

The daemon keeps a Percolator-owned conversation store: one SQLite database (system `libsqlite3`, no third-party wrapper) under `PercolatorHome`, versioned with `user_version` migrations. It holds normalized rows (one shape for every provider: prompt, reply, tool call + input, tool result, notice) with stable row ids and absolute indexes; pictures stay in the attachment store, referenced. An FTS5 index covers prompts, reply text and tool names + inputs; tool outputs are stored, not indexed.

Rows come from the live stream and from provider files by tail ingest (per conversation, how far the store has read). The store wins: stored rows are never rewritten; a provider file rewritten rather than appended to is re-ingested only when it still covers what the store has. History pages and subscribe snapshots read the store; provider files are read only to ingest (and remain what the CLI resumes from). Rows live until their agent or session is forgotten (archive keeps them); the store is reported in Disk usage and never declared disposable.

Rejected: index-only FTS beside provider files (keeps the byte cap and loses history to provider cleanup; a store later would be a second migration); in-memory index rebuilt at launch (launch time and memory grow with history); scan on query (no ranking, latency grows with history); provider file wins on change (a cleaned-up file would erase history).

## Consequences

- History is unbounded by bytes and survives provider cleanup; search, export and stats have one provider-neutral source.
- The store is persisted state with its own schema: changes need migrations; an older daemon must not open a newer `user_version` (it treats the store as absent rather than writing it).
- Ingest is the only place provider formats are read for history; it stays behind `AgentProvider` (`ProviderBoundaryTests`).
- Forget/delete paths must delete store rows; Disk usage must count the store.
- Disk use grows with history (tool outputs included); a size cap is a later decision.
