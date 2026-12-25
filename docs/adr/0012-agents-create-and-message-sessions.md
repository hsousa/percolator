# 0012. Agents create, message and manage sessions

- Status: Accepted; Consent superseded by 0032; transcript reads superseded by 0037; peer message framing superseded by 0043; hop guard, rate cap and held messages superseded by 0062
- Issue: #697

## Context

ADR 0001 limits an agent to its own session and requires a new ADR to widen that. Two uses need more: a session offering to spin off an unrelated fix into its own session + worktree, and a session running bigger work (an epic) by delegating each part to a child session and reacting when each finishes. Agents reach the daemon only through `percolator-mcp` (`.tool` connection, `ToolScope`, default-deny); ADR 0005 makes answering approvals and loosening trust person-only. `session.create` already takes project, workspace, prompt, provider, account, autoName. `SessionStatus` describes the process (idle/running/waiting…), not whether the work is finished. Codex's tool timeout (60 s, ignores cancellation) rules out long-blocking wait tools.

## Decision

Tools `session_create`, `session_list`, `session_send`, `session_stop`, `session_archive`, `session_report`, enforced by the daemon (`ToolScope`), never by the MCP server. Same host only.

**Tree:** a created session records optional `Session.parentID`; depth 1 (a child's create is refused). Defaults: same project, new worktree off the default branch, parent's provider + account, autoName. Parent archived → children detach (parent cleared) and keep running. Detach is person-only; the parent gets one event. `stop`/`archive` reach only the caller's attached children; agent archive removes the worktree only when clean and merged (or no commits), never force.

**Consent:** each create raises a `person.approval` (ADR 0005) unless the session holds a person-granted budget `{max, maxConcurrent}` (offered on that approval, default 5 / 2; revocable). A child counts toward `maxConcurrent` until it reports done/failed, is archived or detached; over the limit the tool refuses, no daemon queue. A parent never answers its children's approvals or questions.

**Report:** optional `Session.outcome {state: done|blocked|failed, summary, at}`, separate from `SessionStatus`, set only by the session's own agent, cleared when a new turn starts. Any session may report.

**Events and messages:** the daemon delivers to an agent as a turn, queued while it is mid-turn and batched at turn end: a child's report, needs-you or crash to its parent; `session_send` from any session on the host. A message is labelled with its sender and framed as information, never as the person; a parent's send to its own child is an instruction labelled "from parent". Hop guard: a send during a message-triggered turn is a hop; > 3 hops in a chain or > 20 sends per session per hour is held for the person. `session_list` shows every live session on the host as metadata (id, name, project, status, outcome), plus git summary and last report for own children; no reading other sessions' transcripts.

Rejected: reach over every session for all tools (one confused agent can wreck others' work); children-only messaging (no peer coordination); always ask / never ask (blocks unattended runs / unbounded spawning); budget set only up front (forgotten before "go"); daemon-queued over-limit creates (invisible pending children); depth > 1 (runaway recursion, deep sidebar); polling or report-only wake (stalled orchestrators, missed needs-you); inbox without wake (peers can't wake an idle session); rate cap without hop guard (slow ping-pong loops); new `SessionStatus` cases for outcome (mixes process lifecycle with the agent's claim); cascading archive (loses unmerged work); transcript reads across sessions (content leaks across projects); cross-host reach (no daemon→daemon trust).

## Consequences

- `ToolScope` gains cross-session rules: a new session-targeting tool request must state whether it reaches self, attached children, or the host.
- Granting/raising a spawn budget and releasing a held message are person-only (add to ADR 0005's list in code).
- Message and child-event turns are never attributed to the person; transcripts and notifications must show the sender.
- New optional `Session` fields (`parentID`, `outcome`, budget) and new requests/events bump `ProtocolVersion`; no `StateStore.schemaVersion` bump.
- Sidebar shows one nesting level; a deeper tree needs a new ADR.
