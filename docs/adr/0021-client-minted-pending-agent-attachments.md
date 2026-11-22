# 0021. New Session stages attachments under a client-minted core agent id

- Status: Accepted
- Issue: #901

## Context

`attachment.begin` takes an `agentID`; the store is `projects/<p>/attachments/<agent local>/`. New Session (#866) composes the first prompt before `session.create`, so no agent exists to upload into. The New Session draft lives in client memory only (per window and host) and may switch project after files are attached. Remote hosts must work; a remote network blip must not lose a draft's files.

## Decision

The client mints the new session's core agent local id (a UUID) when its draft first attaches a file. Uploads go straight to that id's final store dir: `attachment.begin` gains an optional `projectID`; present = `agentID` is a pending core agent of that project (local id must be a UUID and no agent of the project may have it, else `invalidRequest`). `session.create` gains `agentID` (the core agent gets it; an existing agent with it -> `invalidRequest`) and `attachments: [PromptAttachment]` for the first prompt, validated like `agent.prompt` before any checkout. `attachment.movePending{agentID, fromProjectID, toProjectID}` renames the dir on a project switch (refused while an upload into it is open or the target exists); `attachment.discardPending{projectID, agentID}` removes it when the draft drops it. Disconnect keeps the files; a refused create keeps them for a retry with the same id. The sweep removes a dir whose id no agent of the project has, holding no sent entry, older than 24 h. Pending requests are person-only (tools denied); the gate is the project-level one of `session.create`.

Rejected: a separate staging namespace moved into the store at create (second layout, a move that can fail mid-create); uploading after create (prompt-first naming needs the prompt at create, a disconnect strands a session without its prompt); tying pending files to the connection (a blip loses them); re-uploading on a project switch (slow remotely); a host-level pending dir (one more location for sweep, disk usage and recovery).

## Consequences

- Clients may now choose an agent's local id; the daemon validates it (UUID shape, unused in the project) and never trusts it for anything else.
- A store dir may exist for an agent that doesn't (yet): code walking `projects/*/attachments/` must not assume every dir names an agent. Only dirs with no sent entry are orphan-swept, so a sent attachment is still never deleted except with its project.
