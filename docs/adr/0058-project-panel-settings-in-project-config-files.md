# 0058. Project panel settings live in the project's config files

- Status: Accepted
- Issue: #1414

## Context

ADR 0055 put every panel setting in the host's global `config.json`, because agents can write the project's files. Per-project values for host and bundled panels (#1516) then added a third group of tables: `panels.*`, `panels.projects.<id>.*` and `panels.projects.<id>.host.*`, each split again by refresh mode, interval and props. One panel's settings are spread over up to nine places, keyed by a project id nobody can read, and can't be shared with a team. All other project settings are layered from the global file, the repo's `.percolator.json` (Shared) and `.percolator.local.json` (User), and values that need it are trust-gated by hash there (ADR 0007). A panel prop can be the prompt a click sends or feed a command. The panel settings format has had no users besides the maintainer.

## Decision

Panel settings use one shape, `panels.<name>.{refresh, every, props}`, in the global, Shared and User layers. A run takes `panel.json`'s values, then global, Shared, User, then the tab's own props; the mode, the interval and each prop fall back on their own. A project's own panel never takes the global values. Within a project a name means the panel in force there, so there is no split between its own and host panels. `props` from the two repo files are trust-gated like other gated keys and until approved the inherited value applies; `refresh` and `every` are not gated. A person's change made in Percolator keeps an approval that was honoured before it. The old keys are dropped without a migration. This supersedes ADR 0055 only on where values are stored and in which order they apply; its descriptors stand.

Rejected: staying in the global file, regrouped by panel (panels remain the one exception, and nothing can be shared); only the User file (committed values would come later at the same cost); the daemon's database or the panel's cache folder (a second home for the same value, or one Settings can't show); gating refresh too (a prompt for timing that is already clamped); no gate (an agent could silently change what a person's click sends).

## Consequences

- A team can commit a panel's settings, such as which GitHub Project the bundled board shows; each person approves shared props once per change.
- Agents can edit the files, so a prop from a repo layer must never reach a run before its gate is honoured, and an approval is never re-pinned from a hash read after the write alone.
- Values stay with the checkout: removing a project deletes none, adding it again finds them.
- A host panel replaced by a project's own of the same name shares its project values; one that doesn't fit the prop is ignored.
- Values are plain text and may be committed: never a place for secrets.
