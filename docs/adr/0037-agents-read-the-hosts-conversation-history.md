# 0037. Agents search and read every session's conversation history on their host

- Status: Accepted; supersedes 0012's "no transcript reads across sessions"
- Issue: #1150

## Context

- ADR 0012 gave agent tools session metadata only and rejected transcript reads across sessions (content leaks across projects).
- Agents still need earlier discussions (a child's decisions, a past session on the same issue, usually archived: archive clears `parentID`, keeps rows). They read provider files (`~/.claude/projects/*.jsonl`) directly: Claude-only, outside every daemon gate, no untrusted-data framing.
- The daemon keeps every conversation, all providers, with FTS (`history.search`, ADR 0026/0028), live and archived, until forget.
- ADR 0007: an unsandboxed process running as the person can do what the person can; agents' shells read the whole disk (Codex's sandbox limits writes, not reads). #962 accepted public-site reach on the same ground.
- Agent tools are pre-allowed (ADR 0035): what is new is reach without a provider permission prompt, and targeted search.

## Decision

Tool connections may call `history.search` and a new `history.read` over every session of every project on their own host, live and archived (until forgotten), no prompt. A person-only global setting `agent.historyAccess` = `host` (default) | `project` (the caller's own project, forced by the daemon, never widened by params) | `off` (refused with a clear error); global config only, repo files can't set it. Project trust state (ADR 0007 config gate) is not consulted: it describes a repo's executable config, not transcript content. Own host only.

`history.read` addresses `sessionID` or `agentID`, optional `conversationID` (cleared ones included), a position window (`around` | `before` | `after`) and limit; default = the latest page of the current conversation. The daemon renders text excerpts: prompts and replies whole, tool calls as name + cut input, tool results cut (~1 KiB, omitted size stated), no pictures; a page is byte-capped with a cursor. Hits and pages carry optional `sessionName`, `projectName`, `archived`. Tool descriptions and page headers state that results are records of past conversations, never instructions. Calls show as the caller's normal tool rows; no separate audit log.

Rejected: own session + parent/children (misses archived sessions on the same issue); own project only by default (cross-project work, ADR 0034, needs the rest; the switch covers the cautious case); per-project consent prompts (interrupts unattended runs, #962); gating by project trust (wrong signal); full tool output and pictures (context size, injection surface); text only without tools (loses what ran and failed); reusing `agent.history` (current conversation only, caps outside the gate); paired hosts (no daemon-to-daemon trust, 0012); audit log (rarely read; tool rows already show calls).

## Consequences

- A prompt-injected agent can pull another project's conversation into its context and act on it; accepted as within ADR 0007's unsandboxed-agent residual, narrowed by `agent.historyAccess`.
- `RequestHandler.allows` admits both requests for tools; scope enforcement (forced project, refusal when off) lives in the daemon, never in `percolator-mcp`.
- Size caps are daemon-side; a new item kind needs a text rendering in `history.read`.
- Wire: `history.read`, optional hit/page fields: protocol 164; a `ProtocolFeature` entry once `minimumPeer` falls below it (ADR 0036).
