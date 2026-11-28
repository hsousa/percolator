# 0023. The spawn budget is one total, set in Settings

- Status: Superseded by 0032
- Issue: #940

## Context

ADR 0012's consent has a person-granted budget `{max, maxConcurrent}` (default 5 / 2) offered on each spawn approval. Sessions run in parallel anyway, "5, 2 at a time" was hard to explain, and the two steppers don't fit on iPhone.

## Decision

Supersedes only the budget shape in ADR 0012's **Consent** paragraph (0012 is untouched; everything else in it stands).

The budget is one number: `SpawnBudget{max, spent}`, how many sessions the agent may start without asking again. All of them may run at once; the spawn past `max` raises a new approval. `maxConcurrent` is dropped from the type: a stored budget that still has it decodes, the field is ignored and never rewritten (no `StateStore.schemaVersion` bump).

The spawn approval has one Allow (and Deny): Allow starts this child and stores a budget of the host setting `sessions.spawnBudget` (default 5, clamped `1...SpawnBudget.ceiling` 50) with this child counted; a live budget is never replaced by a concurrent Allow. There is no "once": the person revokes per session (`session.revokeSpawnBudget`) as before. The setting is global-config only (a repo file can't raise what its agent may start unasked), written with `host.setSetting`, shown in Mac Settings > Agents.

Rejected: keeping a concurrency cap (sessions already run in parallel; the cap only made refusals the agent had to retry); a per-approval number (steppers on every card, nothing that fits a phone); a per-project setting (a repo layer would decide the person's consent default).

## Consequences

- `ProtocolVersion` 131: `SpawnApprovalAnswer` is `allow|deny`, `SpawnApprovalRequest` loses `suggestedMax|suggestedMaxConcurrent`, `HostSettingKey.spawnBudget`, `HostSettings.spawnBudget`.
- The daemon never answers `sessionBusy` for a spawn; `SessionManager` keeps no reservations.
- A parent with a live budget stays on it even if the host setting changes later; the new value applies to the next grant.
