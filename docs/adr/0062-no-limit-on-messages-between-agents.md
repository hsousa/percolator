# 0062. Nothing limits messages between agents

- Status: Accepted
- Issue: #1596

## Context

ADR 0012 held a `session_send` for the person past 3 hops in a chain or 20 sends per session per hour; ADR 0043 and 0056 kept that. The person asked two sessions to work on a problem together all night and found their messages held in the morning, behind a card that asked to "Release" or "Drop" them. The work had stopped after a few replies. The card read as a permission request, not a loop warning. Any fixed number stops such a run, only later. T3 Code and Orca put no limit on messages between agents; Orca limits how deep workers may start workers, which ADR 0012 (depth 1) and 0032 already cover here.

## Decision

The daemon delivers every valid `session_send`, whatever the length of the exchange or the sender's rate. No message is ever held for the person, and the card, its answer path and the hop count are gone. Only an agent with 64 undelivered messages refuses more, with an error to the sender, until its turn ends. The tool's description and the recipient's prompt tell agents to send only what moves the work forward, never just to acknowledge.

Rejected:
- Higher limits: they stop a long run later, and one that never stops a real run guards nothing.
- Refusing the send with a reason instead of holding it: the overnight run still ends.
- A setting: another mode to explain, for a guard nobody asked for.

Supersedes the hop guard, rate cap and held messages of ADR 0012, 0043 and 0056. Labelling, framing, delivery and routing stand.

## Consequences

- Two agents that keep answering each other use the account's allowance until one stops, the person stops one, or the account's limit is reached. The wording lowers the odds and guarantees nothing.
- A prompt-injected session can keep directing others. Each recipient's own permission mode and approvals are the protection.
- `session.heldMessage.answer`, `session.messageHeld`, `session.messageHeld.resolved` and `SessionSendStatus.held` stay on the wire as shims until the protocol floor passes them (ADR 0036). A new app on an older daemon does not show what that daemon holds.
