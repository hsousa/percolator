---
title: Panels
description: Write your own native tabs (issue lists, review queues, boards, forms) as small programs in any language.
sidebar:
  order: 9
covers:
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelManifest.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelPropsSpec.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelRefreshSpec.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelRefreshScheduler.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelRunner.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelContextState.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelCatalog.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelCommand.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelSchema.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/PanelTree.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/PanelComponents.swift
  - packages/PercolatorCore/Sources/PercolatorMCPKit/PanelTools.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/BundledPanels.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Panels/PanelCustomizer.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Panels/PanelCompareSheet.swift
  - packages/PercolatorCore/Sources/PercolatorPanelsKit/**
  - packages/PercolatorCore/BundledPanels/**
---

A panel is a tab you write yourself: a small program, in any language, that prints what the tab shows. Percolator draws
it with native lists, tables, forms, grids and boards on the Mac, iPhone and iPad, so a list of your pull requests or a board of
your issues looks and behaves like the rest of the app. Agents can write panels for you and check them as they go.

## How a panel works

A panel is a folder holding a `panel.json` and a program. Each time the tab needs drawing, Percolator runs the program
once: it reads one JSON object on its standard input and prints one JSON object, the view tree, on its standard output,
then exits. When you click a button, Percolator runs the program again with what you clicked, and the program prints
the next tree.

There is no long-running process, no web view and no library to install. A shell script with `jq`, a Python file, a
compiled tool or JavaScript on Percolator's own runner (see [JavaScript panels](#javascript-panels)) all work.

Panels come from three places:

- **Panels that ship with Percolator**, such as [My issues](#my-issues), are offered in every session.
- **Your own panels**, in `~/.percolator/panels/<name>/`, are offered in every session on this Mac.
- **A project's panels**, in `.percolator/panels/<name>/` in the project's folder, are offered only in that project's
  sessions, and run only after you approve them (see [Trust](#trust)). A project panel with the same name as one of
  yours replaces it there, and one of yours replaces a bundled panel of the same name.

The folder's name is the panel's name. Open a panel from the toolbar's **+**, or type its title in the command palette
(`⌘K`). If the panel asks for [props](#props), the palette shows them on a form first.

Saving any file in a panel's folder reruns its open tabs at once, so you can edit and watch.

## My issues

**My issues** lists your GitHub issues through the GitHub CLI (`gh`). The menu at the start of its toolbar says what it
lists. Under **Issues** it offers those **Assigned** to you, **Created** by you or that **Mentioned** you anywhere on GitHub,
grouped by repository, and **This Repo**: the session's own repository's issues, when its remote is on GitHub. Below, each of your
GitHub projects lists its [saved views](#a-github-project-view).

The filter menu, beside the text filter, narrows the list by **State** (open, closed, all) and **Label**, and **With Session**
shows only the issues that have a session. While filters are on, its button is filled and shows how many; **Clear Filters** in
the menu turns them off. They stay on when you switch to another list. On iPhone the filter menu is in the navigation bar, beside **⋯**; in a narrow
tab on the Mac or iPad it moves under **…**. **Sort By**, in the same menu, orders the list by when issues were last **Updated** (the default) or **Created**, by **Number**, or by
**Comments** (not in This Repo), newest or highest first; each repository's group sits where its first issue falls.
Changing the sort never fetches again. Labels keep their GitHub colours, and the tab's badge counts the open issues
listed.

**This Repo** and project views nest [sub-issues](#sub-issues) under their parent.

Select an issue to read it, with its Markdown formatted. Its images load once you allow
their site ([Images](#images)), private ones with your `gh` login. Above the text are its status (Open or
Closed when it has none), its issue fields, such as Priority, and who it is assigned to. Below it are the comments,
oldest first: the latest 30 at most, fewer when they are long. The panel says when earlier comments are
left out, marks a very long one **Shortened**, and shows a comment hidden on GitHub without its text, such as
**Hidden as spam**. Refresh the tab to load the selected issue again.

Its buttons and context menu open it in a browser tab, **Start Session** on it in the
project with that repository (you pick the project when several match), **Ask Agent** about it, or **Insert
Reference** (`owner/repo#42` and its link) in the agent's message field. Double-click opens it in the browser.

An issue that already has a session, in any project on the same Mac, is marked **Session** and offers **Show Session** in
place of Start Session. With several, it shows the most recently active one. The row changes by itself when you start or
archive a session.

Without `gh` the tab offers to install it; signed out, **Sign In** runs `gh auth login` in a terminal.

Opening the tab, or going back to a list you looked at a while ago, shows the issues as they were last fetched at once
and brings them up to date a moment later. The tab also refreshes every five minutes while shown. When a refresh fails,
such as without a network, the list stays and a line above it says why.

**Start Session** starts with `Work on #42: <title>` and the issue's link; **Ask Agent** asks the agent to
look at the issue. Change both prompts in **Settings > Panels > My issues**, under Props; `{n}`, `{repo}`, `{title}` and
`{url}` are replaced. The text filter narrows the list as you type, matching any part of a word in the title, number,
repository, author or labels.

Each list holds up to 100 issues: the newest in **This Repo**, the most recently updated in the others. The text filter and
**With Session** look only at those. When there may be more, the panel says so, also when nothing matches. Choose a
**State** or a **Label** to get the latest 100 of those instead.

### A GitHub Project view

Pick a view under its project's name, and the panel lists the issues that view shows on GitHub, so the plan you keep there is
one click from a session. The closed menu names both, such as **Roadmap › Next**. The panel follows the view: its
filter, its sort order, its grouping (one section per value, or per
column of a board) and, as coloured badges, its visible single-select fields
such as Status or Priority, which an issue's details list too. To change any of these, edit the view on GitHub. State and Sort By don't apply here
and are hidden; Label, With Session and the text filter narrow the list without fetching again.

The list holds up to 300 of the view's items (fewer when this panel's prompts are very long) and says when there are more, also when nothing matches. Draft items and pull requests are left out.
A view sorted by a field the panel can't sort by, such as reviewers, keeps the project's own order from there on, and
the panel says so. Only your own open projects are offered, not an organization's.

GitHub doesn't tell other apps when a view is grouped by **Type**, so such a view shows ungrouped.

GitHub may need to give one more permission first. Until then the menu shows **GitHub Projects…** in place of your projects:
choose it, and **Allow** runs `gh auth refresh -s read:project` in a terminal. Refresh the tab afterwards, and it shows the first view of
the project linked to the session's repository, else of the project with the repository's name, else of your newest project. The other
lists work without the permission.

### Sub-issues

In a project view and in **This Repo**, an issue's sub-issues are folded under it, up to 8 levels deep, and the end of its row
says how many are done, such as **3 of 7**. Each level keeps the list's order, and in a grouped view a sub-issue stays with its parent, whatever its own group. To
list every issue at the same level, turn off **Show Hierarchy** in the filter menu. It is the tab's own setting: GitHub doesn't
tell other apps whether a view has its **Show hierarchy** on.

- A project view nests all of an issue's sub-issues, also closed ones and ones outside the view or the project, up to 300 beyond those
  the view lists. Loading them makes a refresh a few seconds longer. The badge still counts only the open issues the view lists.
- This Repo nests the issues it lists, so **State** decides whether closed ones show.
- An issue whose parent isn't in the list is an ordinary row that names it, such as **in #42**.
- While a filter is on, an issue that matches shows under its parents, which open by themselves unless you folded them.

### Customizing My issues

My issues is an ordinary [JavaScript panel](#javascript-panels), so you can [customize it](#customize-a-bundled-panel). It
also makes a good starting point for a panel over another tool's command line.

## Customize a bundled panel

To change a bundled panel, choose **Customize** on its page in **Settings > Panels**, or in its tab's context menu on the
Mac. Percolator copies its folder to `~/.percolator/panels` under the same name, and your copy replaces the bundled one
everywhere, open tabs included. Its settings carry over. The panel's page then shows your copy's folder: edit the files
there.

Updates to Percolator never touch your copy. When the bundled panel changes, the panel's page and tab menu say **Bundled
version updated**. **Compare** shows what changed in the bundled panel, not your own edits, so you can bring over what
you want. **Keep Mine** hides the notice until the bundled panel changes again.

**Reset to Bundled** moves your copy to the Trash of the Mac it is on and brings the bundled panel back. It also works for
a copy you made by hand, but Percolator can't compare one of those.

## A first panel

`~/.percolator/panels/hello/panel.json`:

```json
{
  "$schema": "https://butitworks.com/percolator/schemas/panel.schema.json",
  "panelAPI": 1,
  "title": "Hello",
  "symbol": "hand.wave",
  "run": "./panel.sh",
  "capabilities": []
}
```

`~/.percolator/panels/hello/panel.sh` (make it executable with `chmod +x panel.sh`):

```sh
#!/bin/sh
cat <<'EOF'
{
  "panelAPI": 1,
  "body": {
    "kind": "empty",
    "symbol": "hand.wave",
    "title": "Hello from a panel",
    "message": "Edit panel.sh and save: this tab redraws."
  }
}
EOF
```

Open **Hello** from the palette. If the program fails, the tab says why and shows the end of its error output.

## panel.json

| Key | Required | Meaning |
| --- | --- | --- |
| `panelAPI` | yes | The view tree version the program prints. Today: `1`. A larger number shows "needs a newer Percolator". |
| `title` | yes | The tab's title, up to 200 characters. |
| `capabilities` | yes | The verbs the panel's buttons may run that reach past it: `session.create`, `session.open`, `open.url`, `terminal.run`, `agent.prompt`, `composer.insert`. `[]` declares none. See [Capabilities](#capabilities). |
| `run` | yes | The program: `"./panel.py"`, or a list such as `["python3", "panel.py", "--fast"]`. A path with a `/` is inside the panel's folder and can't leave it; a bare name is looked up on `PATH`, except `percolator-panels`, Percolator's [JavaScript runner](#javascript-panels). Arguments are passed as written, never through a shell. |
| `symbol` | no | An SF Symbol name for the tab. |
| `timeout` | no | Seconds a run may take: 30 by default, at most 120. A run that takes longer is stopped. |
| `props` | no | Inputs and their defaults, such as `{"state": "open"}`; see [Props](#props). |
| `refresh` | no | When an open tab reruns on its own; see [Refresh](#refresh). |
| `words` | no | Extra words the palette matches, up to 32. |
| `context` | no | Percolator state the program reads: any of `"sessions"`, `"tabs"` and `"workItems"`; see [Sessions, tabs and issues](#sessions-tabs-and-issues). |

Unknown keys are ignored, so `$schema` is free for your editor. The program runs in the session's folder (its
checkout); find your own files through `PERCOLATOR_PANEL_DIR`.

### Props

Each key of `props` is one input. Its value is either a plain default (anything but an object) or an object that also
says how to edit it:

```json
{
  "panelAPI": 1,
  "title": "Pull requests",
  "run": "./prs.py",
  "capabilities": [],
  "props": {
    "limit": 20,
    "state": {
      "default": "open",
      "ask": true,
      "kind": "picker",
      "label": "State",
      "options": [ { "value": "open", "title": "Open" }, { "value": "all", "title": "All" } ]
    },
    "prompt": { "default": "Review {url}", "kind": "textarea", "help": "{url} is replaced." }
  }
}
```

| Key | Meaning |
| --- | --- |
| `default` | Required. The value until another is set. A default that is itself an object goes here too: `{"default": {}}`. |
| `ask` | `true` asks for it on a form each time you open the panel. Otherwise it is applied silently. |
| `kind` | `text`, `textarea` (several lines), `picker` (with `options`) or `toggle`. Without it: `toggle` for a `true` or `false` default, else `text`. |
| `label` | Shown instead of the key. |
| `help` | A footnote under the field. |
| `options` | A picker's choices, up to 100: `value` (text) and `title`. |
| `choices` | `true`: your program lists the choices of a `text` prop. See [Choices from your program](#choices-from-your-program). |

A mistake here, or a prop name with a dot, shows as the panel's error.

Every prop, asked or not, can be set in the panel's settings: right-click its tab and pick **Settings…** (on iPhone and
iPad, **⋯ > Settings**), or let the panel offer a button with the `settings.open` [verb](#actions). The same settings are on
the panel's page in **Settings > Panels**, and under **Panels** in a project's settings. Changing a value reruns the panel's
open tabs. A saved value that no longer fits, because the panel changed, is ignored and listed there so you can remove it.

**Save changes to** picks who a change is for:

- **Only Me**: you, in this project. Saved in the project's `.percolator.local.json`, which isn't committed.
- **Shared**: everyone who works on the project, once you commit its `.percolator.json`. Only in a git repository.
- **This Mac**: every project on the host that doesn't set its own. Not for a project's own panels, which never use the
  Mac's values.

A tab uses the props it was opened with, then **Only Me**, then **Shared**, then **This Mac**, then the panel's default. Each
row says where its value comes from and, when another one is used instead, which. **Reset** removes the value from the file
you are changing, and the row shows the one it inherits.

In `.percolator.json`, a shared value looks like this:

```json
{ "panels": { "my-issues": { "every": 300, "props": { "limit": 50 } } } }
```

Prop values in a project's files are used only once you [trust them](/percolator/docs/reference/settings/#trust), because
they reach the panel's program. Until then the page shows them as waiting and the next value applies.

Values are saved as plain text and agents can read them, so don't use props for passwords or tokens.

### Choices from your program

When only your program knows the choices (your projects, a project's views), give a text prop `choices` instead of
`options`:

```json
{
  "panelAPI": 1,
  "title": "Board",
  "run": "./board.py",
  "capabilities": [],
  "props": {
    "project": { "default": "", "label": "Project", "choices": true },
    "view": { "default": "", "label": "View", "choices": { "dependsOn": ["project"] } }
  }
}
```

When the panel's settings open, Percolator runs the program once for each such prop with
`"event": { "kind": "choices", "prop": "view" }` and the form's current values in `props`. It runs again when a prop named
in `dependsOn` changes. Print the choices instead of a view:

```json
{ "panelAPI": 1, "options": [ { "value": "v1", "title": "Roadmap", "symbol": "map" }, { "value": "v2", "title": "Bugs" } ] }
```

- Up to 500 choices, each with its own `value`. `symbol` is optional. An empty list is fine.
- The settings show a menu of the titles. **Other…** lets you type a value that isn't listed, and a saved value that isn't
  listed stays and shows as it is.
- If the program fails, the settings say why, with **Retry**, and the prop is a plain text field meanwhile.
- `context` has what the settings are for: the session when you open them from a tab, only the project on a project's page
  (no `session`), and only `host` on the Mac's own page, where the program runs in your home folder. Handle a missing
  `project` and `session`.
- The run has the same time limit and approval as any other. A project's panel you haven't approved lists nothing.
- `kind` must be `text` (or left out) and `default` a text. The form that asks for `ask` props when you open the panel shows
  a plain text field.

## What the program reads

Standard input is one JSON object:

```json
{
  "event": { "kind": "open" },
  "state": { "scope": "mine", "query": "crash" },
  "props": { "state": "open" },
  "context": {
    "host": "studio",
    "project": { "id": "studio:p1", "name": "App", "path": "/Users/me/Code/app" },
    "session": { "id": "studio:s4", "name": "Fix login" },
    "path": "/Users/me/.percolator/worktrees/app/wt-03",
    "branch": "fix-login",
    "repo": "git@github.com:me/app.git"
  }
}
```

- `event.kind` says why it runs: `open` (the tab opened or needs its first view), `state` (a toolbar control changed),
  `reload` (a file in the panel's folder changed, or you approved it), `refresh` (its own [refresh](#refresh)),
  `choices` (its settings need a prop's [choices](#choices-from-your-program)), `image` (an [image](#images-that-need-a-login) is about to load), and for clicks `callback` or `detail` (see
  [Callbacks](#callbacks)).
- `state` holds the values of the toolbar's controls by id. It is stored with the tab, so it survives a restart and is
  the same on every device.
- `props` are the manifest's defaults, then the values set in Settings, then the tab's own; see [Props](#props).
- `context` describes where the tab is. `repo` is the `origin` remote, else the first one.

### Sessions, tabs and issues

A panel such as "My sessions" or an agent dashboard can read Percolator's own state instead of working it out. List
what it needs in `panel.json`'s `context`, and only those fields are added to `context`:

```json
{
  "panelAPI": 1,
  "title": "My sessions",
  "run": ["percolator-panels", "sessions.js"],
  "capabilities": ["session.open"],
  "context": ["sessions", "tabs"]
}
```

- `sessions`: the project's sessions that aren't archived, most recently active first, at most 200 (past that,
  `sessionsTruncated` is `true`). Each has `id`, `name`, `status`, `branch` (when there is one), `path` (its folder),
  `current` (`true` for the tab's own session), `lastActivity` (an ISO 8601 time) and `agents`, each with `id`,
  `provider` and `status` (`running`, `waiting` or `idle`).
- `tabs`: the session's open tabs in order, at most 100 (past that, `tabsTruncated` is `true`). Each has `id`, `kind`
  (`agent`, `terminal`, `browser`, `preview`, `panel`, `diff`, `files`, …), `region` (`main`, `bottom` or `side`) and,
  when it has one, `title`. Which tab is selected differs per device, so it isn't there.
- `workItems`: the sessions started on an issue, in every project of the Mac, that aren't archived, most recently active
  first, at most 200 (past that, `workItemsTruncated` is `true`). Each has `session` (its id, for `session.open`),
  `tracker` (`github`, `gitlab`, `forejo`, `linear` or `jira`), `reference` (`#42`, `ENG-12`) and `url`, the issue's
  address. When several sessions are on one issue, the first is the one to show. Compare addresses ignoring case.

Each one also reruns the tab when it changes: `sessions` when a session of the project is added, archived or renamed, or
its branch, status or an agent's status changes (not for activity alone); `tabs` when a tab opens, closes, moves or
changes its title; `workItems` when a session on an issue starts, is archived or goes away. These follow the same rules for hidden tabs as `on` in [Refresh](#refresh). The state is read-only:
a panel still acts only through its buttons.

The same facts are in the environment: `PERCOLATOR_HOST`, `PERCOLATOR_PROJECT`, `PERCOLATOR_PROJECT_ID`,
`PERCOLATOR_PROJECT_PATH`, `PERCOLATOR_SESSION_ID`, `PERCOLATOR_PATH`, `PERCOLATOR_BRANCH`, `PERCOLATOR_REPO`,
`PERCOLATOR_PANEL` (its name) and `PERCOLATOR_PANEL_DIR` (its folder). `PERCOLATOR_PANEL_CACHE` is a folder of its own
where the program may keep files between runs. Never write into the panel's own folder: every change there reruns the
tab, so a program that does loops.

## What the program prints

Exit with status 0 and print one view tree, at most 1 MB. Its `panelAPI` must equal the manifest's. Anything else (a
non-zero exit, a bad tree, a timeout) keeps the last good view on screen under an error notice with Retry.

```json
{
  "panelAPI": 1,
  "badge": { "text": "3", "role": "attention" },
  "toolbar": [
    { "kind": "segmented", "id": "scope", "value": "mine",
      "options": [ { "value": "mine", "title": "Mine" }, { "value": "all", "title": "All" } ] },
    { "kind": "search", "id": "query", "placeholder": "Filter" },
    { "kind": "button", "id": "new", "title": "New", "symbol": "plus", "style": "primary",
      "action": { "verb": "open.url", "url": "https://github.com/me/app/issues/new" } }
  ],
  "body": {
    "kind": "list",
    "selection": "single",
    "sections": [
      { "id": "open", "title": "Open", "emptyText": "Nothing open",
        "rows": [
          { "id": "42", "title": "Login fails on iPad", "subtitle": "#42 · opened by sam",
            "icon": { "symbol": "exclamationmark.circle", "role": "error" },
            "badges": [ { "text": "bug", "tint": "#D73A4A" } ],
            "accessories": [ { "kind": "date", "value": "2026-12-18T09:30:00Z" } ],
            "actions": [ { "title": "Open", "symbol": "safari",
                           "action": { "verb": "open.url", "url": "https://github.com/me/app/issues/42" } } ],
            "detail": { "kind": "detail", "title": "Login fails on iPad",
                        "fields": [ { "label": "State", "value": "Open", "role": "attention" } ],
                        "text": "Tapping Sign In does nothing on iPadOS 26." } }
        ] }
    ]
  }
}
```

`badge` draws on the tab. `toolbar` holds controls above the body. `body` is one of the components below. `stale` says the
tree is an old one to [show first](#show-the-last-result-first).

## Components

Every component draws with the platform's own controls; a panel never sets fonts, sizes or free colours.

- **list**: sections of rows. `selection` is `none` (default), `single` or `multi`. `header` holds up to two detail or
  form nodes above the first section, such as a summary or a one-line "add" form.
  - **section**: `id`, `title`, `footer`, `collapsible`, `collapsed` (the first state; the person's choice is kept),
    `emptyText` (without it an empty section hides), `rows`.
  - **row**: `id`, `title`, `subtitle`, `body` (plain text, up to 4 lines), `icon`, `badges`, `accessories`, `actions`,
    `check` (a leading checkbox that runs its action with the new value), `disabled`, `detail` (shown when the row is
    selected: a detail, form, empty, loading or error node), `lazyDetail` (ask the program for the detail on
    selection), `children` (rows nested under this one, such as a CI run's jobs and their steps, or a comment's
    replies; up to 8 levels; ids must be unique across the whole list, and a repeated one fails the run) and
    `collapsed` (whether a row with children starts folded; it starts open otherwise, and the person's choice is
    kept).
  - A row with children shows a disclosure arrow and its children indented under it. Click the arrow, or use `→` to open
    a row and `←` to fold it (pressed again, they move to its first child or its parent).
  - Clicking selects; double-click or `↵` runs the row's first action; all actions are in its context menu (with
    several rows selected, in a submenu per row). On iPhone a tap shows the detail, or runs the first action when there
    is none; actions are also on swipe. In a wide tab the list keeps room for the selected row's detail beside it; in a
    narrow one the detail covers the list, and on iPhone it is a sheet. A row shows no action buttons, so repeat the important actions in its `detail`.
  - Badges follow the subtitle on its line. When space runs out the subtitle shortens first, then the badges that
    don't fit fold into a `+N` badge.
- **table**: a list's `sections`, `selection` and `header`, plus an `id`, `columns` and an optional `sort`; see
  [Tables](#tables).
- **detail**: `title`, `subtitle`, `fields` (label/value lines, each with an optional `role`, `monospaced`, or
  `format: "date"`), `text` (a plain paragraph; `monospaced: true` for logs and stack traces, `markdown: true` for
  Markdown) and `actions`. Markdown draws headings, lists, task lists, quotes, tables, code blocks and [images](#images), and keeps your line breaks. HTML other than
  `<img>` shows as text. A web link opens in a browser tab of the session, so declare `open.url` in
  `capabilities`; other links do nothing.
  `sections` adds groups of entries under the text, such as comments, reviews or the steps of a run. A section has an `id`,
  a `title`, an optional `note` (say here when you left some out) and `entries`; an entry has an `id`, a `title`, and optional `icon`, `badges`, `date` (ISO
  8601) and `text`, with `markdown` or `monospaced` as above. Each entry is drawn as its own card. Section ids must be unique in
  a detail and entry ids in their section; a repeated one fails the run. Percolator
  apps from before sections leave them out.
  The actions stay in a bar at the top while the rest scrolls under it. The first `primary` action shows its title, up to
  two others with a `symbol` show as icons, and the rest are in the **⋯** menu, so give the actions people need most a symbol.
  A selected row's or card's detail closes with its Close button, `Esc` or a click on empty space (on iPhone, swipe it
  down). If it is a form with typed values, Percolator asks before discarding them.
- **form**: `id`, `title`, `fields`, `submit` (a button with an action) and an optional `cancel`. Fields have a `kind`
  (`text`, `textarea`, `picker`, `segmented`, `toggle`, `date`), `id`, `label`, `placeholder`, `value`, `options`
  (picker and segmented), `required`, `disabled`, `help` and `error`. A date's value is `yyyy-MM-dd`, or a full ISO
  8601 date and time with `time: true`. To show a validation message, print the form again with `error` on the field.
- **grid**: `tiles`, each with `id`, `title`, `subtitle`, `icon`, `badges`, `actions`, `disabled`.
- **board**: `columns` of cards (tiles that may also have `accessories`, and `detail` or `lazyDetail` as a row does). A
  selected card's detail floats over the right side of the board (its Expand button covers the whole board), over all of it
  when the tab is narrow, or in a sheet on iPhone. A card with a detail
  needs an `id` no other card has; a repeated one fails the run. A column has `id`, `title`, `tint`, `limit`
  (shown as count/limit, highlighted when over), `droppable` and `emptyText`. Set the board's `move` to a callback id and
  cards can be dragged between columns.
- **empty**, **loading** and **error**: a full-tab state. Empty has `symbol`, `title`, `message` and an `action`;
  loading a `title`; error a `title`, `message` and `retry` (shows Retry, which reruns the last event). An error you
  draw is your own message; a failed run is shown by Percolator.

A detail with a section:

```json
{
  "kind": "detail", "title": "Login fails", "text": "Tapping **Sign In** does nothing.", "markdown": true,
  "sections": [
    { "id": "comments", "title": "Comments", "entries": [
      { "id": "1", "title": "kim", "date": "2026-12-05T12:00:00Z", "text": "Same here." }
    ] }
  ]
}
```

Toolbar controls: `segmented` and `picker` (`id`, `title`, `value`, `options`), `search` (`id`, `placeholder`,
`value`), `toggle` (`id`, `title`, `symbol`, `value`), `button` (an action with an `id`), `menu` (`id`, `title`, `symbol`,
`items`) and `spacer` (no fields). The values of all but buttons, menus and spacers come back in `state`. Controls draw from the leading edge in order, the
primary button last at the trailing edge; the controls after a `spacer` sit at the trailing edge too, before the
primary button (only the first spacer counts, and on iPhone it does nothing). Older Percolator apps draw a spacer as a
small "needs a newer Percolator" mark. A picker in the bar shows only its chosen option; its `title` is its tooltip and VoiceOver
label, and names its submenu when it moves into the `…` menu, so give options titles that read on their own ("All
labels", not "All"). A picker that decides what the panel lists can say `"prominent": true`: it stays visible in a narrow tab
and on iPhone. Give its options a `section` to list them under headings, and a `shortTitle` for their name there; the closed picker shows
`title`.

A `menu` holds pickers, toggles and buttons, and nothing else; its button shows its `symbol`. For a filter menu, give each picker and toggle a `default`,
the value that filters nothing. The button then shows how many are set to something else, and the menu gets **Clear Filters**. Leave
`default` out for one that hides nothing, such as a sort. Apps older than this show a menu as the "needs a newer Percolator" mark.

```json
{ "kind": "menu", "id": "filters", "title": "Filter", "symbol": "line.3.horizontal.decrease.circle", "items": [
  { "kind": "picker", "id": "state", "title": "State", "value": "closed", "default": "open",
    "options": [ { "value": "open", "title": "Open" }, { "value": "closed", "title": "Closed" } ] },
  { "kind": "toggle", "id": "mine", "title": "Mine Only", "value": false, "default": false } ] }
```

With a multi-selection list, toolbar buttons act on the selected rows.

Row and card **accessories**: `text`, `date` (an ISO 8601 date, shown relative), `count` (a number and optional
`symbol`), `symbol` (with a `label` for VoiceOver) and `progress` (`value` from 0 to 1; without one, a spinner).

A **button** (toolbar, row, tile, detail, empty state, form submit) has a `title`, an optional `symbol`, `style`
(`primary` or `destructive`), `disabled`, `confirm` (a native confirmation with `title`, `message`, `button` and
`destructive`) and either an `action` or a `form`. A button with a `form` opens that form in a sheet; its submit runs.

### Tables

A table's rows are a list's rows, with `cells`: a value per column id. The row's `title` and `subtitle` make up the first
column.

```json
{
  "panelAPI": 1,
  "body": {
    "kind": "table",
    "id": "issues",
    "selection": "single",
    "columns": [
      { "id": "title", "title": "Issue", "sortable": true },
      { "id": "status", "title": "Status", "sortable": true },
      { "id": "updated", "title": "Updated", "width": "small", "sortable": true },
      { "id": "estimate", "title": "Estimate", "hidden": true },
      { "id": "session", "title": "Session" }
    ],
    "sort": [{ "column": "updated", "descending": true }],
    "sections": [
      { "id": "open", "title": "Open", "rows": [
        { "id": "12", "title": "Fix the crash", "subtitle": "#12", "cells": {
          "status": { "badges": [{ "text": "Todo", "role": "neutral" }] },
          "updated": { "value": { "kind": "date", "value": "2026-05-01T10:00:00Z" } },
          "session": { "action": { "title": "Start", "action": { "verb": "callback", "id": "start" } } }
        } }
      ] }
    ]
  }
}
```

- A column has an `id`, a `title`, and optionally a `width` (`small`, `medium` or `large`; without it, what its cells
  need), `hidden` (until the person shows it) and `sortable`. An entry with the id `title` names the first column. Two columns
  with the same id fail the run.
- The first column stays while the others scroll sideways. The table's `sticky` says how many do: `2` keeps the next one too, `0` none. It counts
  places, so a column moved there stays. Where they would fill the tab, fewer stay.
- A cell has a `value` (any of a row's accessories), `badges`, or both. With an `action` it is a link that runs it. A row has
  one line, so `body` and `accessories` don't show.
- A section's title stays under the column headings while its rows scroll, and `children` indent in the first column.

Click a heading to sort by it, again for descending, and once more to stop. A second heading sorts within the first.
**Your program does the sorting**: the choice arrives in `state` under the table's `id`, as
`[{"column": "status", "descending": true}]`, first column first. No value, or `[]`, means your own order; say what that is in
the table's `sort`, so its heading shows it. No toolbar control can have the table's `id`.

Every click on a heading runs the program, so keep what you fetched in the cache folder and sort that when `event.kind` is
`state`. Fetching again makes each click wait.

On the Mac, drag a heading to move its column and its edge to resize it (double-click the edge for the width it started
with). The first column resizes but doesn't move. Right-click a heading, or touch and hold it on an iPad, to show and hide columns. Percolator keeps these with the tab, on every
device, and never runs the program for them.

Where the tab is too narrow for columns, as on an upright iPhone, the same rows show as a list: texts join the subtitle, badges and dates
go where a row's do, and the cells' actions are in the row's menu. Percolator apps from before tables show a placeholder instead.

## Styling

Colour comes from meaning, not paint. `role` is one of `neutral`, `info`, `success`, `attention`, `error` and `merged`,
and works on badges, icons and detail values. Where you need a specific colour (a label's colour, a project's), badges,
icons and board columns also take one `tint` such as `"#D73A4A"`. Percolator derives light and dark versions that stay
readable, so any tint works in both appearances. A colour is never the only cue: badges have text, symbols have labels.

Text never wraps unless the component says so; long titles truncate, with the full text in the tooltip and for
VoiceOver.

## Actions

A button's `action` is a verb Percolator runs when a person clicks. A panel's output never runs anything by itself.
A click that opens a tab takes you to it, on iPhone and iPad too.

| Verb | Fields | What it does |
| --- | --- | --- |
| `open.url` | `url` | Opens an http(s) link in a browser tab of the session. |
| `open.file` | `path`, `line`, `column` | Opens a file of the session in a preview tab, at a line and column (1-based). |
| `session.create` | `project` or `remote`, `name`, `prompt`, `branch`, `worktree`, `provider`, `autoName`, `issue` | Starts a session: in `project`, else in the project whose git remote matches `remote` (you pick when several match), else in the panel's project. With `branch` it gets a worktree on that branch, reusing one that exists. `issue` is the address of the issue the session is about, whatever the prompt says; an address that isn't an issue's fails. |
| `session.open` | `session` or `branch` | Shows a session, or the newest session on a branch (a new worktree on it when there is none). |
| `panel.open` | `panel`, `props`, `region` | Opens a panel's tab (the same panel and props reuse one). `region` is `main`, `bottom` or `side`. |
| `terminal.run` | `command`, `terminal`, `cwd`, `close` | Runs a command in a terminal tab of the session, by the login shell. A click on the same button reruns it in the same terminal once it exited. `close: "onSuccess"` closes the terminal when the command succeeds. |
| `agent.prompt` | `text` | Sends a prompt to the session's agent, as if you typed it. |
| `composer.insert` | `text` or `path` | Puts text, or a file of the session as an attachment, in the agent's message field. Nothing is sent. |
| `copy` | `text` | Copies text. |
| `refresh` | | Runs the panel again. |
| `settings.open` | | Shows the panel's settings: its props and how it refreshes. Changes nothing by itself. |
| `callback` | `id`, any other fields | Runs your program with the click; see below. |

Only clicks run verbs. An agent can open, check and read panels, but never click their buttons.

A panel that can't work until it is configured can say so with an `empty` body and a button to its settings. Saving a value
reruns it:

```json
{
  "panelAPI": 1,
  "body": {
    "kind": "empty",
    "title": "Pick a repository",
    "action": { "title": "Configure", "action": { "verb": "settings.open" } }
  }
}
```

### Capabilities

`capabilities` in `panel.json` lists the verbs that reach past the panel which its buttons may run: `session.create`,
`session.open`, `open.url`, `terminal.run`, `agent.prompt` and `composer.insert`. A click on one it doesn't list,
or a callback's `then` naming one, fails and the button says which verb is missing. `open.file`, `panel.open`, `copy`,
`refresh`, `settings.open` and `callback` need no listing. Write `[]` for a panel whose buttons need none of them; a `panel.json`
without `capabilities` doesn't run.

The list says what the panel's buttons can do, not what its program can: the program runs as you and can run any
command. Checking a panel (an agent's `panel_check`, or the last run in **Panels** settings) warns about a button whose
verb isn't listed and about a name Percolator doesn't know.

## Images

An image in a detail's Markdown, or in an entry of its sections, is drawn in its place: `![alt](https://…)` or an `<img>` tag with
`src`, `alt`, `width` and `height`. In a heading or a table it stays a link.

Loading an image tells its site your IP address and when you read the page, so nothing loads until you say so. Until then a box shows
where the image is from. **Always Load from** *site* loads every image of that exact site in this panel, now and later, on all your
devices. Clicking the site's name opens the image in the browser instead. The panel's settings list the sites you allowed, each with **Remove**.

- The Mac that runs the panel fetches the image. Only `https` addresses on the public internet load, also when the site redirects:
  an image on a private network never shows.
- PNG, JPEG, WebP, HEIC and GIF load; SVG doesn't. Animated GIFs play while they are on screen. With Reduce Motion on they wait for **Play**.
- Click an image to see it larger. An image that is a link opens its link; its context menu has **View Image**.
- Images are kept in memory only, and a refresh doesn't load them again.

### Images that need a login

If your images need a login, add `"images": true` to `panel.json`. Before Percolator loads one from a site you allowed, it runs the program with:

```json
{ "event": { "kind": "image", "url": "https://tracker.example.com/files/12.png" } }
```

Print where to fetch it and with which headers. Both are optional: without `url` the address stays as it is.

```json
{ "panelAPI": 1, "image": { "url": "https://tracker.example.com/api/files/12", "headers": { "Authorization": "Bearer …" } } }
```

The headers go only to the site in that address. They are dropped when it redirects to another one, and are never saved or sent to your
devices. Check the address before you add a login: whoever wrote the text chose it.

## Callbacks

A `callback` runs the program with `event.kind` `callback`, its `id`, the verb's other fields as `args`, and what the
click carried:

- A row or toolbar button: `rows`, the ids of the rows it acts on.
- A form's submit: `form` (its id) and `values` (each field's value by id).
- A row's checkbox: `row` and `value`.
- A board move: `move`, with `card`, `from`, `to` and `index`.
- A lazy detail: `event.kind` is `detail` with `row`, the id of the selected row or card. Print the whole tree again with
  that `detail` in it. If a later tree leaves it out while it is selected, it stays on screen and your program is asked
  for it again, so keep details you already loaded in your cache folder. A `then` in that
  answer doesn't run: nobody clicked.

The program does the work (closes the issue, merges the branch) and prints the next tree. That tree may carry a top-level
`then`: one more verb run under the same click, such as `open.url` for the pull request it just made. `then` can't be
another `callback` or `refresh`.

```json
{
  "panelAPI": 1,
  "body": { "kind": "loading", "title": "Creating the branch…" },
  "then": { "verb": "session.open", "branch": "fix-login" }
}
```

Callbacks of a tab run one at a time, in click order. While one runs, its button shows progress; if it fails, the
button shows why.

## Refresh

Without `refresh`, a tab reruns only when it opens, when a toolbar control changes and when its folder changes. Add one
of:

- `"refresh": 300`: every 300 seconds.
- `"refresh": {"every": 300, "hidden": "backoff", "watch": ["Sources"], "on": ["git", "agent"]}`.

`every` is between 10 seconds and a day. `hidden` says what happens while the tab isn't on screen: `backoff` (the
default; the wait doubles up to 30 minutes, and showing the tab reruns it at once if it is stale), `always` or `paused`.
`watch` lists up to 16 paths in the session's folder whose changes rerun the tab (`.` is the whole folder). `on` reruns
the tab when the session's git state changes (`git`), an agent finishes a turn (`agent`), a session of the project
changes (`sessions`), the session's tabs change (`tabs`) or a session on an issue comes or goes in any project
(`workItems`); the last three come with `context` ([Sessions, tabs and issues](#sessions-tabs-and-issues)).

When only such events caused a run, `event.on` lists them: `{"kind": "refresh", "on": ["workItems"]}`. A panel over a
slow or rate-limited tool can then redraw what it fetched last instead of asking again. A run for `workItems`
alone leaves the interval as it was; any other run starts it over.

### Show the last result first

A panel over a slow tool can keep what it fetched in its cache folder and print that at once with a top-level
`"stale": true`. Percolator shows it, then runs the program again straight away with `event.kind` `refresh`; fetch in that
run. It works whether or not `panel.json` has `refresh`. In answer to a `refresh`, or to a `detail` nobody clicked for, `stale`
does nothing, so a panel can't keep itself running. If you change a toolbar control before the new result is
there, the refresh still follows that run.

```json
{
  "panelAPI": 1,
  "stale": true,
  "body": { "kind": "empty", "title": "No open pull requests" }
}
```

### Progress

While a panel first loads, or a rerun you caused (a toolbar change, **Refresh** or **Retry**) takes more than a moment,
the tab's icon becomes a spinner. On iPhone and iPad it is the icon in the title. Reruns on their own show none.

You can override how often each panel refreshes in its settings, next to its [props](#props); see
[Settings](/percolator/docs/reference/settings/).

## Trust

Your own panels run as you, like any program you install. A project's panels come with the code you check out, so
Percolator runs one only after you approve it: the tab shows **Approve to run** with the panel's folder and what its
buttons can do, from its [capabilities](#capabilities). Approval covers
the exact contents of that folder; any change, even a single byte, asks again. You can approve and review project
panels in the project's **Panels** settings. Revoking a project's trust revokes its panels too.

## Schemas

Two JSON Schemas describe what Percolator reads, generated from the app's own types:

- `panel.json`: `https://butitworks.com/percolator/schemas/panel.schema.json`
- the view tree: `https://butitworks.com/percolator/schemas/panel-tree.schema.json`

Put `"$schema"` with the first URL in `panel.json` for completion and checking in your editor. The schemas of the
version you run are also in `~/.percolator/schemas/`. Validating your program's output against the tree schema catches
typos that Percolator would otherwise ignore.

## JavaScript panels

Percolator ships a JavaScript runner, so a panel needs nothing installed. Point `run` at it and your script:

```json
{
  "panelAPI": 1,
  "title": "Branches",
  "symbol": "arrow.triangle.branch",
  "run": ["percolator-panels", "panel.js"],
  "capabilities": ["session.open"]
}
```

The script is a file in the panel's folder (a path outside it is refused) and defines `render(input)`. It gets what the program would read on standard input (`event`, `state`, `props`,
`context`, each an empty object when missing) and returns the view tree, which the runner prints:

```js
function render(input) {
  const result = percolator.run(["git", "branch", "--format=%(refname:short)"]);
  if (result.status !== 0) {
    return { panelAPI: 1, body: { kind: "error", title: "Couldn't list branches", message: result.stderr, retry: true } };
  }
  const rows = result.stdout.split("\n").filter(Boolean).map((name) => ({
    id: name,
    title: name,
    actions: [{ title: "Open Session", symbol: "arrow.right.circle", action: { verb: "session.open", branch: name } }],
  }));
  return { panelAPI: 1, body: { kind: "list", sections: [{ id: "branches", rows }] } };
}
```

What the script can call:

| Call | Does |
| --- | --- |
| `percolator.run(argv, { stdin, timeout })` | Runs a command, such as `["gh", "issue", "list"]`, in the session's folder and returns `{ status, stdout, stderr }`. A bare name is looked up on `PATH`; status 127 means it wasn't found. `stdin` is optional text; `timeout` is an optional number of seconds, after which the command is killed (status 137). |
| `percolator.runAll([argv, …])` | Runs several commands at once and returns their results in order. An entry may also be `{ argv, stdin, timeout }`. |
| `percolator.cache.read(name)`, `percolator.cache.write(name, text)` | Keeps text files between runs in the panel's own cache folder. A name is a plain file name, no folders; `read` returns `null` for a missing file. |
| `console.log(…)` | Writes to standard error, which the tab shows when a run fails. |

Commands are lists of arguments, never a shell line, and they return when they finish: `render` may be `async`, but
there are no timers or network calls to wait for. Everything outside the script goes through a command. If the script
throws, the tab shows the error with its file and line.

## Examples

A list of the repository's open pull requests with `gh` and `jq`, refreshed every five minutes and when the branch
changes:

```json
{
  "panelAPI": 1,
  "title": "Pull requests",
  "symbol": "arrow.triangle.pull",
  "run": "./panel.sh",
  "capabilities": ["open.url", "terminal.run"],
  "refresh": { "every": 300, "on": ["git"] }
}
```

```sh
#!/bin/sh
set -e
gh pr list --json number,title,author,url,isDraft,updatedAt --limit 50 | jq '
(if length > 0 then {badge: {text: (length | tostring), role: "info"}} else {} end) + {
  panelAPI: 1,
  body: (if length == 0 then {kind: "empty", symbol: "checkmark.circle", title: "No open pull requests"} else {
    kind: "list",
    sections: [{id: "open", rows: map({
      id: (.number | tostring),
      title: .title,
      subtitle: "#\(.number) · \(.author.login)",
      badges: (if .isDraft then [{text: "Draft", role: "neutral"}] else [] end),
      accessories: [{kind: "date", value: .updatedAt}],
      actions: [
        {title: "Open", symbol: "safari", action: {verb: "open.url", url: .url}},
        {title: "Check Out", symbol: "arrow.down.circle",
         action: {verb: "terminal.run", command: "gh pr checkout \(.number)", terminal: "checkout"}}
      ]
    })}]
  } end)
}'
```

A form that starts a session on a new branch, with a callback that checks the name, in Python:

```python
#!/usr/bin/env python3
import json, re, sys

request = json.load(sys.stdin)
event = request["event"]

def form(error=None, name=""):
    branch = {"kind": "text", "id": "branch", "label": "Branch", "required": True, "value": name}
    if error:
        branch["error"] = error
    return {"kind": "form", "id": "start", "title": "Start work",
            "fields": [branch, {"kind": "textarea", "id": "prompt", "label": "Prompt"}],
            "submit": {"title": "Start", "style": "primary", "action": {"verb": "callback", "id": "start"}}}

tree = {"panelAPI": 1, "body": form()}
if event["kind"] == "callback" and event["id"] == "start":
    values = event["values"]
    name = values["branch"].strip()
    if not re.fullmatch(r"[A-Za-z0-9._/-]+", name):
        tree["body"] = form("Use letters, digits, dots, dashes and slashes.", name)
    else:
        tree["then"] = {"verb": "session.create", "branch": name}
        if values["prompt"]:
            tree["then"]["prompt"] = values["prompt"]
print(json.dumps(tree))
```

## With an agent

Agents in Percolator have panel tools: `panel_list` lists the panels a session can open and any problem with them,
`panel_check` runs one once and returns its tree as an outline, its errors and its error output (and, with a Mac app
connected, a picture of it) or, for a `choices` event, the choices it lists, `panel_open` opens it as a tab and `panel_read` reads an open tab. So you can ask an agent
to "make a panel of my review requests": it writes the folder, checks it until it runs clean, and opens it for you.

An agent never clicks a panel's buttons, and a project panel an agent writes still waits for your approval before it
runs. See [Agent tools](/percolator/docs/reference/agent-tools/) for the full list.
