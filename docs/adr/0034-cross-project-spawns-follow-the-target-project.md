# 0034. Cross-project spawns follow the target project's consent

- Status: Accepted
- Issue: #1132 (amends 0032 Policy and Plan; 0012 depth/attachment stand)

## Context

`session_create`/`session_plan` spawn only into the parent's project; cross-repo work (epic #1123's relay in a sibling project) needs a person to start the session by hand. ADR 0032 resolves plan policy session grant -> `Project.planApproval` -> host, written for one project. A child in another project would let an `allow` project (or a schedule's grant) start agents unasked in a project the person set to `ask`. Project ids are host-local; agents only learn project names from `session_list`, which shows only projects with a live session.

## Decision

**Target.** Optional `projectID` on `SessionSpawnParams` and each spawn-plan item; nil = parent's project. Only a project already added on this host; unknown id refused (`notFound`); the daemon never adds a project. Tools take `project` (id or name): `percolator-mcp` resolves it from `session.list`, whose answer now carries every added project `{id, name}` (`session_list` prints them; the tool keeps its name). Exact id first, then case-insensitive name; unknown/ambiguous -> tool error listing `name (id)`. `base` resolves in the target's repo.

**Consent.** The project is part of an item's match (with provider, model, workspace kind); an implicit plan carries it. A cross-project item's policy is the target project's `planApproval`, else the host's. `Session.spawnGrant` covers only items in the parent's own project. A plan asks if any item's policy is `ask` (one card, no partial approval). The card names the project on every item outside the parent's project (Mac + iPhone).

**Children.** Attached as today (`parentID`, counted by `maxLiveChildren`, child events, `completion`, `session_send`). Sidebar unchanged (#704): top-level row in its own project with the ↗ "From <parent>" marker, outside the parent's rollup.

Rejected: parent project's policy (an `allow` project spawns unasked into an `ask` one); stricter of both (two `allow` projects still need consent, no safety gain over target's); a grant covering every project (one schedule tick opens all projects); a `project_list` tool (one more tool, same data fits `session_list`); renaming `session_list` (breaks saved permission entries, #950 words); daemon resolving free-text names (untyped wire field, still no project listing); remote-host projects (ids host-local).

## Consequences

- Wire: `SessionSpawnParams.projectID`, plan item `projectID`, `session.list` answer `projects`, all optional: `ProtocolVersion` bump, no schema bump (`Session.plan` stores the item's project).
- Policy lookup is per item, not per plan: every consumer of 0032's policy chain must pass the item's project.
- Plans stay host-local; a spawn never crosses hosts.
