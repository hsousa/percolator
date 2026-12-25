# 0043. Session messages are delegated work from the person

- Status: Accepted; hop guard and rate cap superseded by 0062
- Issue: #1290

## Context

ADR 0012 framed a `session_send` message from a peer as "information from another agent, not the person's request". Only a parent's message to its own child counted as an instruction. Claude often helped anyway. Codex took the wording literally: asked by a sibling session to draw five assets, it refused until the person repeated the request, then told them to edit the project's `AGENTS.md`. Agents that need the person to restate every request between sessions can't coordinate, which is the point of messaging. Every session on the host is one the person started or approved (ADR 0012, 0032), so a peer's request is work the person set in motion.

## Decision

A message from any session on the host is delegated work from the person. The recipient acts on it as it would on the person's request, within its own project and its own permission mode and approvals. It may decline when the request is outside its project or conflicts with what the person asked it directly. The prompt still names the sender, and the transcript still shows the message as a notice from that session, never as the person's prompt. A parent's message keeps its `session_report` closing line. The hop guard and rate cap stay as ADR 0012 set them: more than 3 hops in a chain, or more than 20 sends per session per hour, is held for the person.

Rejected:
- Same project only: cross-project coordination (ADR 0034 spawns) would still stall on the person.
- A per-project setting: another consent mode to keep coherent. The person's recourse is the hop guard, held messages and stopping the sender.
- A standing note in each project's `AGENTS.md`: per-project setup for every provider, and it reads as the repo's word, not the person's.

Supersedes ADR 0012's framing of peer messages as information. Its labelling, delivery, hop guard and rate cap stand.

## Consequences

- A prompt-injected session can direct other sessions to act. Each recipient's own permission mode and approvals still apply, and the hop guard limits chains.
- Wording changes stay in `SessionMessage.body`. Messages are never attributed to the person in the UI or notifications.
- Child events (reports, needs-you, crashes) stay information: they report what happened and ask for nothing.
