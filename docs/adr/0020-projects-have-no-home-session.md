# 0020. Projects have no home session

- Status: Accepted; no project workspace and the client-side project page superseded by 0067
- Issue: #703

## Context

Since #115 every project has a home: `Project.homeSessionID`, a `.root` session named after the project that the daemon keeps (`ensureHome` on `project.add` and `project.setDefaultAccount`, `ensureHomes()` at startup: adopt the oldest live root session or create one). The home carries project-level UI: the Home tab (`Surface.home`: details, archived history) and the project part of its Settings tab; the sidebar folds it into the project header. Rename, retitle and provider rules special-case it. ADR 0012 adds child sessions, outcome badges and rollups, and the sidebar redesign (#703) wants a name-only project header with every session, the old home included, as an ordinary row; the person wants to archive every session of a project and reach zero.

## Decision

A project has no home session. `project.add` creates no session; nothing creates, adopts or recreates one; every session, root or worktree, is ordinary and archivable. Project-level UI moves to a client-side project page: selecting the project header (client scene selection: a session or a project, per window) shows its Overview (details, archived history, New Session) and Settings, fed by existing project data and requests; no daemon layout for projects.

Existing data: `homeSessionID` is no longer read or written (older files decode, the value is ignored); former homes stay as ordinary root sessions with their names; `.home` tabs are dropped from stored layouts on load.

Rejected: optional home (keeps a special session and its rules for little gain); keep the home and draw it as a pinned row (can't go to zero sessions); a daemon-owned project workspace with its own layout (new wire/layout concept for a page that needs no terminal or agent); project settings in a sheet or the Settings window (the project page stops being a place); archiving untouched homes on upgrade (the daemon archiving what the person didn't ask to).

## Consequences

- A project may have zero sessions; every client handles an empty project (header only in the sidebar, New Session on its page).
- `Surface.home` is retired: new layouts never contain it; rename/retitle/provider rules lose their home special cases.
- Selection is session-or-project in `ClientSceneState`; the daemon knows nothing of it (no wire change for selection).
- Removing `homeSessionID` from the wire and `.home` from layouts is a wire change: `ProtocolVersion` bump; no `StateStore.schemaVersion` bump (older files still load).
- Sessions/AGENTS.md "Project home (#115)" and the `homeSessionID` mentions in app AGENTS.md change with the implementation.
