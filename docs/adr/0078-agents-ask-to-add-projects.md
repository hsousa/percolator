# 0078. An agent may ask to add, clone or create a project

- Status: Accepted
- Issue: #1732 (amends 0034 Target; its Consent stands)

## Context

ADR 0034 lets an agent start sessions in other projects of its host, but only ones already added: "the daemon never adds a project". Work that spans a repo not in Percolator yet stops until the person adds it by hand. Adding a project widens what agents and `files.*` can reach (ADR 0007), cloning brings in content nobody has reviewed, and the person is often away when the agent asks.

## Decision

An agent may ask the daemon to add a folder, clone a repository or create a project, on its own host only. Nothing is read, cloned or created until the person allows it on a card, which waits until answered, like the async plan card (ADR 0032); the agent keeps working and is told the outcome. The card shows the folder or URL, the destination, the space and the agent's reason, marked as the agent's words. The suggested space is that of the agent's own project.

The person can change the space and location, and the name of a new project, before allowing. The daemon acts on the person's answer, never on the agent's original request, and reports the final name, space and path to the agent.

Allowing adds that one project and grants nothing else: sessions in it follow its own plan approval (ADR 0034), and its commands stay untrusted (ADR 0007, 0047).

Rejected: the 60 s person-only approval of ADR 0005 (expires while the person is away); never (the person does by hand what the agent already described); a read-only card (a wrong folder or space means deny and retry); adding silently under an `allow` project (one project's consent would open any folder on the host); allowing sessions in the new project with the same click (hides a second decision in the first).

## Consequences

- The request, the card and its answer are wire additions; the answer carries the person's values.
- An agent can never answer its own request: only a person's client can, as for plans.
- The daemon checks the destination again when the answer arrives: it may have been taken since the request.
- A clone can fail after Allow; the agent and the person both hear it, and nothing is left behind.
- Requests stay host-local, like spawns (ADR 0034).
