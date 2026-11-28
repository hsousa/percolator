# 0032. Spawn consent is a declared plan, approved asynchronously

- Status: Accepted
- Issue: #1031 (with #1023, #1024; implementation #1069; supersedes 0023 and the Consent paragraph of 0012)

## Context

ADR 0012/0023 consent: each `session_create` blocks on a `person.approval` (45 s, under Codex's 60 s tool timeout); Allow silently stores a budget of `sessions.spawnBudget` (default 5) more sessions, told only in the card's secondary line. The card shows one child, not how many will follow or what for (#1023); a person who asked for child sessions still gets interrupted, and an unanswered card fails the call while they are away (#1024); a spawn past the budget stalls unattended work again (#1031). Plan text is agent-written (ADR 0007): the daemon can enforce only count, workspace kind, provider/model. Scheduled tasks (#383) will need sessions that start children with no one present.

## Decision

**Plan.** An agent declares what it will start with `session_plan`: summary, items `{title, purpose, provider?, model?, workspace kind}`, `parallel|sequential` (shown, not enforced). One Allow covers exactly that plan. Each `session_create` spends an unused item whose provider/model/workspace kind match; prompts are written at create time, not pinned. A create with no matching item raises an implicit one-item plan built from its own arguments. The plan is stored on `Session` (optional field) until spent, revoked by the person, or the session is archived; a new plan replaces the unspent remainder (its card says so). Needing more = a new plan, whose card shows only the new items.

**Asynchronous.** `session_plan` and a plan-less `session_create` return `pending` at once. The card has no expiry: it lasts until answered, replaced or the session is archived. The answer reaches the agent as a turn (like child events); for an implicit plan the daemon starts the session itself on Allow and reports the result in that turn. A create inside an approved plan never blocks. Open cards: <= 2 per session, <= 8 per host.

**Policy** `ask|allow`, most specific wins: session grant -> `Project.planApproval` -> host `sessions.planApproval` (default `ask`). Host: global config only, `host.setSetting`. Project: daemon-stored, set only by a person-only request (project settings, Mac + iOS); either direction. Session grant: persisted on `Session`, set only by the daemon (nothing sets it yet; #383 runs a schedule's sessions with the grant the person ticked on the schedule), never by a tool. `allow` approves at once and shows the plan as an info row in the transcript.

**Bound.** `sessions.maxLiveChildren` (default 8, clamp 1...50, global only). Live child = attached (`parentID`), not archived, no `outcome` done/failed (blocked counts). At the cap a create is refused with a clear error and the item stays unspent; no daemon queue. Depth 1 stands.

**Card.** "Start N sessions?", the summary marked "As described by the agent", one row per item (title, purpose, non-default provider/model/workspace), the parallel/one-at-a-time tag, Deny / "Allow N"; collapses after 5. No partial approval, no steppers. Same on Mac and iPhone.

Rejected: keeping the budget with a louder card (Allow still grants more than shown); asking per session with no plan (one card per child); a `/sessions` composer grant or other person-turn pre-grant (an async card that never expires removes the stall; one less mechanism); daemon-side intent detection in prompt text (spoofable); any turn by the person counting as consent (agent or pasted text spawns unasked); policy in repo files (`.percolator.json`/`.local.json`: agents can write them, ADR 0007); full prompts pinned in the plan (child 4's prompt depends on child 1's result); partial approval (per-item controls on a phone card); a daemon queue at the cap (invisible pending children); `deny` policy value (rarely useful).

## Consequences

- Removed: `SpawnBudget`, `session.revokeSpawnBudget` (-> revoke plan), `sessions.spawnBudget` (read once as the cap's fallback), the 45 s spawn wait. A stored `Session.spawnBudget` still decodes, is ignored and never rewritten.
- New optional `Session.plan|spawnGrant`, `Project.planApproval`, plan requests/events/results: `ProtocolVersion` bump, no `StateStore.schemaVersion` bump.
- Person-only (ADR 0005 list in code): answering and revoking plans, setting `Project.planApproval`; setting `Session.spawnGrant` has no request at all.
- Plans and policy are host-local; remote clients answer and edit them like any person connection.
