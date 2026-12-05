# 0042. Every percolator tool is pre-allowed on every provider

- Status: Accepted
- Issue: #1289

## Context

ADR 0035 pre-allowed only `session_create` and `session_plan`, and only on Claude. Every other percolator tool (browser, workspace, session, simulator, history, editor, disk) went through the provider's own permission prompt. That prompt shows only a tool name and its arguments. The daemon already limits what each tool can reach (`ToolScope`: own session, own attached children, spawns and plans behind the plan policy and card, prunes of declared-disposable output only, history behind `agent.historyAccess`). On Codex the prompt never reached the person: its MCP tool approvals were answered "method not found" and read as a rejection (#1288). Agents that can't open a tab, list sessions or reply to a message can't work unattended, which is the point of sessions that coordinate.

Codex 0.166.0 reads `mcp_servers.<name>.default_tools_approval_mode` (`auto|prompt|writes|approve`, validated at load).

## Decision

Every launch that carries Percolator's own MCP server pre-allows all of that server's tools. Claude gets `--allowedTools=mcp__<server>` (the whole server). Codex gets `-c mcp_servers.<server>.default_tools_approval_mode="approve"`. A launch without Percolator's server allows nothing, so another server with the same name is never pre-allowed. The daemon's scoping is the only gate for percolator tools. Other MCP servers keep their provider's prompts, which reach the person as permission cards (#1288).

Checked: on Claude the person's own deny and ask rules still win, and plan mode still asks.

Rejected:
- Listing tools one by one: every new tool would need a decision and a code change, and a missed one prompts for no reason.
- Pre-allowing only read-only tools: `browser_*` and `session_send` are the ones agents need most to work unattended.
- Keeping Codex out of it: Codex and Claude would drift on what an agent can do without asking.

Supersedes ADR 0035. Amends ADR 0037 (history tools were never pre-allowed; now they are) and ADR 0039's residual (the provider prompt for browser tools no longer applies).

## Consequences

- A prompt-injected agent can drive every percolator tool without asking: browse and act on signed-in sites (ADR 0039), message any session on the host (ADR 0043), read history as `agent.historyAccess` allows, prune its own disposable output. Each tool's reach is still the daemon's `ToolScope`.
- A new percolator tool is pre-allowed from its first launch. Its daemon request must be scoped (`ToolScopeRoutingTests`), and anything needing the person must ask through the daemon (a card or a person-only request), never through the provider prompt.
- Plan mode and the person's own Claude ask/deny rules still ask.
