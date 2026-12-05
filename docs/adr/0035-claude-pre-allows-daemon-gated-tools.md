# 0035. Claude pre-allows the tools the daemon gates itself

- Status: Superseded by 0042
- Issue: #1114

## Context

Under Claude's permission modes that ask, `session_create` and `session_plan` could prompt twice: Claude's request for the MCP call, then the daemon's plan card (ADR 0032, 0034). The daemon does not always ask: the `allow` policy (host, project or session grant) and a matching approved plan item start the child at once, leaving Claude's request as the only prompt there.

Every path of `session.spawn` / `session.plan` is the person's setting or answer. Tool-only, own session, depth 1; input, parent and `maxLiveChildren` are checked and refused by the daemon. A child starts only from an approved plan item, the `allow` policy, or the person's Allow on a card; a plan is approved only by the policy or the person. The policy is the target project's (ADR 0034; another project must already be added) and comes from a daemon-set grant (own project only), a person-only project request or the global config (stripped from repo layers; changing it over the wire is person-only; editing the file is ADR 0007's residual). A child gets the permission mode its own project and host settings resolve to, never the parent's.

## Decision

Every Claude launch that has the percolator MCP file passes `--allowedTools=mcp__<server>__session_create,mcp__<server>__session_plan`. The daemon's policy and card are the gate. No other percolator tool is listed; a launch without the file lists none.

Checked against Claude Code 2.1.331: the person's deny and ask rules still win; plan mode still asks; the `--mcp-config` server replaces a project `.mcp.json` server of the same name.

Rejected: keeping both prompts (the card already says what starts, Claude's says only the tool name and arguments); the daemon answering Claude's permission request itself (the request can't tell a person's ask rule from the default, so it would override theirs); pre-allowing only under `ask` (policy changes live, flags are set at launch; `allow` means start without asking).

## Consequences

- At most one prompt per spawn or plan, except plan mode and the person's own ask rules.
- Under `allow` or inside an approved plan nothing prompts; auto mode's classifier no longer reviews either call. Prompt, base ref and effort stay unpinned, as in ADR 0032.
- A tool joins the list only when the daemon gates every path of its request; widening what `session.spawn` / `session.plan` do without the person's setting or answer breaks this decision.
- Codex is unchanged.
