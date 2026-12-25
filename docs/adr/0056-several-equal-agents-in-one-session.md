# 0056. A session holds several equal agents

- Status: Accepted; hop guard and rate cap superseded by 0062
- Issue: #1454 (amends 0012, 0032, 0043)

## Context

`Session.agents` is a list, and conversation, queue, turn, settings, limit, pending request and tasks are already per agent. But nothing adds or removes an agent, the first one (`coreAgentID`) is special (its tab can't close; messages, child events and panel verbs go to it), and `accountID`, `unread` and `outcome` are per session: a Claude and a Codex agent can't each have an account, and one agent's turn clears another's report. The person wants agents of any provider side by side in one checkout, without a child session.

T3 Code runs one agent per thread and delegates to child threads; Orca runs several agents per worktree. Neither has a default agent: messages name their recipient and results return to whoever asked.

## Decision

**Equal agents.** No main or preferred agent. A session may reach zero agents; `session.create` still makes one. An open agent tab = a live agent: closing the tab closes the agent (a working one, background tasks included, asks first, then is stopped). The daemon keeps a closed agent's record, conversation and queue; reopening (⇧⌘T, or history search while the session isn't archived) restores it with its queue paused.

**Per agent:** account, unread, outcome and name. The session's unread and outcome are derived. Combined state, most urgent first: needs you, working, limit reached or stopped, blocked or failed, unread, handoff, done.

**Creating.** The person's New Agent composer creates the agent with its first prompt, never before. An agent starts with a blank conversation and a briefing: the session, the other agents, the shared checkout (don't revert changes you didn't make), how to message, and that the person's direct instructions win.

**Routing.** A sender may name an agent. Child session events go to the agent that started the child, an added agent's events to its adder. Anything else goes to the agent the person last prompted (daemon-recorded), else the most recently active; with no agents it is refused. Messages between agents of a session use `session_send`'s framing, hop guard and rate cap.

**Agents adding agents.** Consent is ADR 0032's plan and policy, with the session's own checkout as another kind of item. The new agent's permission mode is never looser than its adder's. It counts toward the live children cap, a child session's additions toward the original session's cap; the person's own additions don't count. The adder is woken by its report, needs-you or crash, and may close only agents it added; if the adder closes, they carry on. An agent added by an agent can't add agents or start sessions; a child session's own agent may add agents but still can't start sessions.

Rejected: a fixed or reassignable main agent (a hidden special case); a preferred agent, above all one agents can hand over (the person's prompts change destination unasked); closing a tab but keeping its agent running (invisible work in the checkout); one writer at a time (defeats parallel work, and shell commands can't be classified); overlap warnings (shell edits escape tracking); always seeding another agent's conversation (cost, context limits; #900 owns cross-provider seeding); closing added agents when they finish (loses a tab the person may continue in); a cap on the person's own agents.

## Consequences

- No code may assume `agents.first` exists or is special; `coreAgentID` and `canClose`'s exception go away.
- Stored sessions migrate: the session's account, unread and outcome move to its agents. New wire fields and requests bump `ProtocolVersion`; no shims for older clients beyond the window's rules.
- `ToolScope` must identify the calling agent, not only its session: reports, closing and nesting are decided per agent.
- Agents in one checkout can overwrite each other's edits. A child session with its own worktree remains the answer when isolation matters.
- A per-agent account removes `agent.setProvider`'s single-agent refusal; moving a started conversation stays #900.
