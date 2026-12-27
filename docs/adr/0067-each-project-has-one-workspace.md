# 0067. Each project has one permanent workspace

- Status: Accepted
- Issue: #1412

## Context

A person wants a place per project that outlives its branches: a planning chat that starts sessions, terminals, a browser tab on the project's board, panels (ADR 0050). ADR 0020 retired the home session and made the project page client-side, rejecting a daemon-owned project workspace because that page "needs no terminal or agent"; it does now. Everything such a place holds (agents, terminals, tabs, layout, history, `sub session:<id>`) is keyed by a session on the wire and in the database. ADR 0060 announced a workspace per space.

## Decision

Every project has one workspace: an ordinary `.root` session that the project names in `Project.workspaceSessionID` (optional). The session carries no mark. The daemon makes it when the project is added, and at startup for a project without one, creating the session and setting the field in one transaction. A field naming a missing or archived session is cleared at load and startup makes a new one; one naming a session this build can't read is left for the build that can. `project.openWorkspace` answers it and makes a missing one (idempotent). The field stays optional: an older daemon has none and a save can fail, and the client then shows the project's page without tabs. The workspace is named after the project and is never archived, renamed or retitled on its own; it goes with its project. Clients show it as the project's page, with regions and tabs like a session's. Overview is a client-side tab, always first in main, never stored in the layout. Closing a chat's tab closes its agent (ADR 0056); Overview lists closed agents to reopen. `.root` sessions stay as they are.

Rejected: making it on first use (a third state, a project without a workspace yet, in every client and command); a flag on the session (two sessions could carry it); its own kind of record (every session-scoped request, event and tab would learn a second owner, and older apps could not show it); a workspace per space (a folder holding several projects can be added as a project; no treatment of the sidebar made the extra level clear); sessions without a project plus pinned sessions (no fixed place behind a project's name); replacing `.root` sessions (projects outside git have no other kind).

## Consequences

- Supersedes ADR 0020 where it rejects a project workspace and keeps the project page client-side. No session becomes a workspace by adoption, and a project may still have zero sessions besides its workspace.
- The workspace a space was to get (last consequence of ADR 0060) is dropped.
- Whatever lists or counts a project's sessions leaves its workspace out (sidebar rows, live counts, Command-1 to 9); whatever looks for running work includes it (project removal, restart when idle, the merge queue's project folder check).
- A workspace nobody has used costs a row: its git status is followed only once it is shown or holds an agent or terminal.
- An older app shows every workspace as an ordinary session; the daemon refuses its archive or rename. An older daemon drops the field: the workspace is then an ordinary session, and nothing is lost.
- A running turn or terminal job in a workspace holds back the merge queue's update of the project folder, like any `.root` session's (ADR 0063).
