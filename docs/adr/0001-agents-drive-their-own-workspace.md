# 0001. Agents drive their own session's workspace

- Status: Accepted
- Issue: #67

## Context

Agents reach the daemon through `percolator-mcp`, a `.tool` connection holding a per-launch token scoped to one session and agent (`ToolScope`); `RequestHandler.allows` is default-deny. Today a tool may open/close its own browser tabs and drive simulators, nothing else in the layout. The daemon owns each session's layout (`layout.apply`, pushed as `session.upserted`); tab selection and keyboard focus are per client window (`ClientSceneState`) and never on the wire, so nothing can tell a client to show a tab an agent opened.

## Decision

An agent may change only its own session's layout: open diff, files, tasks and terminals (plain shell or a configured preset, never an arbitrary command), close, move, resize and collapse tabs. It may never close or move `agent`/`tasks` tabs, nor a hand-off terminal (one running an agent's TUI), and opens only its own agent's tasks. Closing a terminal ends its shell, as in the UI. Diff and files open in the side region unless the agent names one, so a reveal doesn't cover the conversation. Always on: no setting, no approval prompt. The daemon enforces all of it in `RequestHandler.allows`; the MCP server is not trusted.

New request `layout.reveal{sessionID, surface}`: the daemon checks the tab exists, un-collapses its region if collapsed (a normal layout change), then pushes the one-shot event `layout.revealed{sessionID, surface}` to every connection that receives the session's `session.upserted`, remote clients included. Nothing about the reveal is persisted. Each window showing that session selects the tab; keyboard focus stays where it is, no window is raised, no session is switched. Clients may issue it too.

Rejected: cross-session or project-wide reach (needs an authorization model, no caller yet); close-only-what-you-opened provenance or per-action grants (persisted provenance + prompts for little gain inside one's own session); a `reveal` field on `layout.apply` (couples a one-shot UI hint to persisted layout mutation); reveal as persisted selection (selection is per window by design); focus-stealing or window-raising reveal (interrupts typing); daemon-installed skills (no install path per session, Claude-only; MCP server `instructions` reach every client).

## Consequences

- A new `Surface` kind must decide whether agents may open/close/move it (`RequestHandler.allows` + `ToolScopeRoutingTests`).
- `layout.revealed` is UI-only: clients never persist it and must ignore a surface they don't show.
- Agent-facing guidance lives in the MCP server's `instructions` and tool descriptions, not skills.
- Widening reach beyond the own session needs a new ADR.
