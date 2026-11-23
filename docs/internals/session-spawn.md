# Session spawn (#699, ADR 0012)

Code: `Sessions/SessionManager+Spawn.swift`, `Sessions/SpawnApprovals.swift`.

- `session.spawn` (tool only; `RequestHandler.allows` = own session; non-tool `permissionDenied`) -> `createSession(_:parentID:)` (`parentID` set in the same insert). Parent archived `invalidRequest`; parent itself a child `permissionDenied` (depth 1, checked again after the approval wait); prompt trimmed 1...64 KiB else `invalidRequest`. Child = parent's project/account/provider(unless `provider`), `.newWorktree(baseRef: base)` (nil = configured default branch) or `.root` (`projectRoot`, non-git always), autoName.
- Consent: live budget with room -> no prompt; running children (attached, not archived, outcome not done/failed; blocked counts) + in-flight reservations >= `maxConcurrent` -> `sessionBusy` with the reason, no queue, no approval. No budget or exhausted (`spent >= max`) -> `SpawnApprovals.ask` (45 s injected clock, under Codex's 60 s tool timeout; <= 2 open per session, <= 8 total, else `personDenied`): once = this child, budget = stored on the session (`spent` counts this child), deny/expiry/tool gone `personDenied`. `spent` +1 before the create, undone if it fails; a detached child (`parentID` nil) frees its slot, keeps its `spent`.
- Person-only: `session.spawnApproval.answer` (`PersonOnly.candidate` `.answer`, handler answers; budget validated `SpawnBudget.isValid`, invalid = `invalidRequest`, approval stays open) `session.revokeSpawnBudget` and `session.detach` (#704, `detachSession`); tools are denied all by `allows`. Open approvals replay after a hello (`pendingNotices`). A new session-targeting tool request states reach (self/children/host).


## Wire (123, detach 124, `PercolatorProtocol/SessionSpawn.swift`)
- Tool-only `session.spawn`; person-only `session.spawnApproval.answer` (unknown answer fails the request) `session.revokeSpawnBudget` and `session.detach` (124, -> `.session`); events `session.spawnApproval|.resolved`. `Session.parentID|spawnBudget` optional, malformed -> nil. `SpawnBudget.isValid` (1...`ceiling` 50, concurrent <= max) = THE rule for daemon and UI. `SessionSpawnWireTests`.
