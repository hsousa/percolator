# 0050. Native panels are programs that print typed view trees

- Status: Accepted
- Issue: #1414

## Context

People want to shape their IDE with their own tools: issue and PR lists, work boards, review queues, "new branch/worktree" forms, written by an agent and reloaded live. Other tools do this with web views or with JS run inside the app against a large API, and treat the result as fully trusted code. Percolator's constraints: only the daemon runs processes and touches the filesystem; clients are thin (Mac, iOS, remote hosts) and must draw the same thing; ADR 0007 rejects WebViews for untrusted content; repo-supplied commands need the person's approval (ADR 0007, 0047); the layout is daemon-owned and tab kinds unknown to a peer survive a round trip. Free-form UI already has a home: HTML in a browser tab (ADR 0022).

## Decision

A panel is a folder holding `panel.json` (declares `panelAPI`, title, symbol, run command, refresh, timeout, props) and a program in any language. The daemon runs it one-shot per render: the event, the placement's state (toolbar values), context (host, project, repo, session, branch, path; also as `PERCOLATOR_*` env) and props go in as JSON on stdin; one view tree comes out on stdout; the process exits. Callbacks (button, submit, board move, lazy row detail) are another run with that event. Saving any file in the folder reruns open placements.

The view tree is typed in PercolatorProtocol, decoded tolerantly (an unknown node draws a "needs a newer Percolator" placeholder; a new node kind is a `ProtocolVersion` bump) and validated by the daemon against the manifest's `panelAPI`. The vocabulary is fixed: toolbar (segmented, picker, search, button, toggle), list (sections, rows, accessories, badges, actions, selection), detail, form, grid, board, empty/loading/error, root badge. Styling is semantic roles only, plus one hex tint on badges, row/card icons and board column accents, from which one shared rule derives light and dark fill/text pairs that pass contrast.

Panels are defined on the host (`~/.percolator/panels`, plus read-only bundled ones) or in a project (`.percolator/panels`); a project panel wins by name; a panel is shown only within the scope it is defined in. A project panel runs only after the person approves the hash of its folder, again after any change. Customizing a bundled panel copies it under the same name, recording the bundled version it came from (Compare, Reset to Bundled). In v1 a panel is a tab of a session layout (`Surface.panel`); its toolbar state is stored with the tab; row selection is per client.

Actions are data in the tree: a fixed set of daemon-owned verbs (`session.create` with a git remote or project, `session.open`, `open.url`, `open.file`, `panel.open`, `callback`, `copy`, `refresh`, `terminal.run`, `agent.prompt`, composer insert), run only when a person's client reports a click, never because a program printed them. A callback run may only redraw or return one verb, which runs under that same click. A panel may ask for a native confirmation; otherwise none. Agents list, open, check and read panels; they never trigger an action.

Refresh triggers (timer, file watch, session events) run while the tab exists; a hidden tab's gap doubles from the base interval up to 30 min, showing it reruns at once when stale; the manifest sets the default, the person may override per panel (backoff, always, paused). A failed run keeps the last good tree with an error banner; 30 s default timeout, capped output.

Rejected: a long-lived JSON-lines process per tab (lifecycle, crash and remote handling for state one-shot runs don't need); JS embedded in the daemon (a second API to design and secure, runaway code inside the daemon, JS-only authors); opaque JSON passed to clients (late per-client errors); a WebView or CEF page with a JS bridge (ADR 0007; doesn't look native; browser tabs remain for free-form UI); free colours and layout (panels stop looking like Percolator); panel output triggering verbs or agents acting through panels (a refresh or a prompt injection could start sessions); per-client filter state (Mac and iOS disagree, lost on restart); pins outside sessions through a config key (superseded by daemon-owned workspaces, designed separately); a standalone Mac panel window (scope unclear outside a session).

## Consequences

- Panels run with the person's privileges: host panels freely, project panels after hash approval. Never let panel output reach a verb without a person's click, and never forward `panel.act` from a tool connection.
- Every component needs a Mac and an iOS renderer matching one design spec; the panel gallery fixture renders every node and state.
- New components or fields are wire additions with tolerant decode; the JSON Schema published for authors is generated from the Protocol types, never hand-written.
- Any future daemon-owned layout (project or host workspaces) can hold panel tabs without changes here; the scope rule decides which panels it offers.
- A panel that needs a project from a git remote depends on the daemon resolving remotes to projects (several matches: the person picks; nothing remembered).
