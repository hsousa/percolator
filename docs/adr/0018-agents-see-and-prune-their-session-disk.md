# 0018. Agents see and prune their own session's disk

- Status: Accepted
- Issue: #799 (#810)

## Context

ADR 0017 made `disk.usage` and `disk.reclaim` owner-only: tool-scoped connections (`percolator-mcp`) refused. The agents running in a session are what writes most of a checkout's disposable output (test, VM, perf runs), yet they can neither see how much they left nor clean it up between the daemon's triggers (archive/prune, low space).

## Decision

Tool-scoped connections may call `disk.usage` and `disk.reclaim` only for their own session (`scope.sessionID`), and `disk.reclaim` only with the declared `disk.disposable` rules applied to that session's checkout, under the same guarantees as the daemon sweep (ignored files only, no symlink follow, in-use skips). Free pool slots, other sessions, idle held-slot build output and simulator caches stay owner-only. `percolator-mcp` exposes them as `disk_usage` and `disk_prune`. This replaces 0017's "tool scope denied"; the rest of 0017 stands.

Rejected: read-only tool (agent can see the waste but must ask the person to click); hint-only (no numbers); full `disk.reclaim` for agents (an agent could cost the person warm slots or another session's builds).

## Consequences

- `ToolScope.admits` / `RequestHandler.toolMayApply` must narrow `disk.*` per session and per item; a new reclaim item kind is owner-only unless a later ADR says otherwise.
- An agent prune can only remove what a project already declared disposable; the declaration stays the safety boundary.
