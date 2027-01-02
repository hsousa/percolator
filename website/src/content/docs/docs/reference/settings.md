---
title: Settings reference
description: The config files Percolator reads, which keys go where, which need your trust, and what each key does.
sidebar:
  order: 1
covers:
  - packages/PercolatorCore/Sources/PercolatorCore/Config/PercolatorConfig.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Config/ConfigSchema.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Config/ConfigLoader.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Config/ResolvedConfig.swift
  - apps/mac/Sources/Shell/ProjectEditor.swift
  - apps/ios/Sources/Shell/ProjectEditorPage.swift
  - packages/PercolatorUI/Sources/PercolatorUI/IconEditor/*
  - apps/mac/Sources/Settings/PanelsPane.swift
  - apps/mac/Sources/Shell/ProjectPanelsSection.swift
  - apps/mac/Sources/Shell/CleanupRulesSection.swift
  - packages/PercolatorClient/Sources/PercolatorClient/CleanupRulesModel.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/DisposableRule.swift
  - apps/ios/Sources/Shell/PanelsSettingsPage.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Panels/PanelSettingsViews.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Panels/PanelPropsSettings.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Panels/PanelSettingsForm.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Panels/PanelSettingsSheet.swift
  - packages/PercolatorClient/Sources/PercolatorClient/Panels/PanelSettingsPresentation.swift
---

Most settings have a place in the app: Settings for your Mac, and a project's settings for a project. An agent can also [suggest a project's settings](/percolator/docs/guides/sessions-and-worktrees/#set-up-a-project-with-an-agent). You can also edit the config files by hand. This page lists the keys.

## Config files

| File | Scope | Commit it? |
| --- | --- | --- |
| `~/.percolator/config.json` | Global: every project on this Mac. | No. |
| `.percolator.json` in the project root | Shared: everyone who uses the project. | Yes. |
| `.percolator.local.json` in the project root | Personal: you, in this project. | No. Percolator adds it to the repo's git exclude file when it writes the file for you. If you create it by hand, ignore it yourself. |

Files are JSON with comments allowed. All keys are optional. A missing file is fine.

Percolator merges the layers in this order, and the later layer wins for each key: built-in defaults, global file, shared file, personal file. Lists replace the earlier list; they are not combined. Settings you change in the app are written to these files and keep your comments and key order.

If a file cannot be read, or a value has the wrong type, Percolator skips that part, logs the problem and keeps the rest. Unknown keys are reported the same way.

### Global-only keys

These apply only in `~/.percolator/config.json`. In a project file they are ignored:

`claude`, `codex`, `remote`, `linkPreviews`, `xcslot`, `host`, `push`, `disk.lowSpace`, `disk.idleBuildHours`, `disk.buildLimit`, `agent.historyAccess`, `sessions.autoName.instructions`, `sessions.planApproval` and `sessions.maxLiveChildren`.

### Project-only keys

`disk.disposable` is read only from the shared and personal project files.

## Trust

A project file can carry commands. If you clone a repo you do not know, those commands must not run on their own. Percolator holds back these keys from a project's files until you approve them:

- Commands: `terminals[].command`, `worktrees.setup.command`, `worktrees.teardown.command` and the `resolve` command of a `sessions.autoName.references` entry.
- `agent.permissionMode`
- `agent.env` and `env`
- `agent.appendSystemPrompt`
- `worktrees.directory`
- `panels.<panel name>.props`

`mergeQueue.verify` and `mergeQueue.landed` are approved on their own. The ones in the shared file are approved on the [merge queue's card](/percolator/docs/guides/merge-queue/#approve-it-first). The ones in your personal file are approved with that file.

Until you approve, everything else in the file still applies. Approve a project from its review prompt, which lists exactly what you are trusting. If the file changes later, Percolator asks again. A personal file that git does not track is judged separately from the shared file, because an agent could write to it. Settings in your global file are always trusted.

A project's `.claude/settings.json` and `.mcp.json` are approved on their own. Percolator never applies them without your approval.

## Sessions

`sessions`

| Key | Type | Meaning |
| --- | --- | --- |
| `defaultWorkspace` | `"worktree"` or `"root"` | Where a new session works: in its own git worktree, or in the project's folder. `worktree` by default. |
| `autoName.enabled` | boolean | Name a new session from its first prompt. On by default. |
| `autoName.model` | string or list of strings | The model that names it. A list is tried in order. The default is `["apple", "cheapest"]`. `apple` is the on-device model, `cheapest` is the session provider's own naming model, and anything else is a model id. |
| `autoName.retitleTurns` | number, 0 to 10 | Rename the session once, after this many agent turns, with more context. Default 3. 0 turns it off. |
| `autoName.references` | list | Patterns in a prompt that name something outside, such as an issue. Each has `pattern` (with a named group `id`), `label` and `resolve` (a command that fetches the text, needs trust). Unset uses the built-in issue reference. A list, even an empty one, replaces it. |
| `autoName.instructions` | string | Extra naming instructions. Global only. |
| `issuePrompt` | string, up to 8 KB | What New Session starts with when you [open it from an issue](/percolator/docs/guides/sessions-and-worktrees/#sessions-from-an-issue). `{n}`, `{ref}`, `{repo}`, `{title}` and `{url}` are filled in. Empty uses the default. |
| `planApproval` | `"ask"` or `"allow"` | Whether a plan an agent makes needs your answer. `ask` by default. Global only. |
| `maxLiveChildren` | number, 1 to 50 | How many unfinished child sessions and agents added by agents one session may have. Default 8. Global only. |

## Worktrees

`worktrees`

| Key | Type | Meaning |
| --- | --- | --- |
| `directory` | string | The folder that holds the project's worktrees. Supports `~` and `{project}`. By default, `~/.percolator/worktrees/` plus the name of the project's folder, or the name you gave the project. Needs trust. It cannot be inside a dot-folder of your home folder or inside another project. |
| `baseRef` | string | The git ref new worktrees branch from. Unset uses the project's default branch, or the main checkout's `HEAD` if Percolator can't find one. |
| `branchPrefix` | string | Prefix for the branches Percolator creates when it names a session. Empty by default. |
| `reuse` | boolean or table | Keep and recycle finished worktrees. A boolean sets only `enabled`. |
| `reuse.enabled` | boolean | Turn the pool on or off. On by default. |
| `reuse.maxFree` | number, 0 to 64 | Free worktrees kept per project. Default 4. The least recently released beyond that go. |
| `reuse.idleDays` | number, 1 to 365 | A free worktree unused this many days is removed. Default 7. |
| `reuse.wipe` | list of git pathspecs | Ignored files deleted when a worktree is recycled, such as `*.profraw`. Empty by default. |
| `setup.copy` | list of globs | Ignored files, such as `.env`, copied from the project folder into a new worktree. |
| `setup.link` | list of paths | Folders, such as `node_modules`, linked from the project folder. |
| `setup.command` | string | Runs in the worktree's Setup terminal. Needs trust. |
| `setup.wait` | boolean | The first prompt waits until the setup command exits successfully. Off by default. |
| `teardown.command` | string | Runs before a worktree is removed or recycled. Needs trust. |

`setup.copy` and `setup.link` work only on files inside the project folder.

## Landing

`landing`: how and when agents [land finished work](/percolator/docs/guides/merge-queue/#choose-how-work-lands). The shared file's values are read from the branch work lands on. In your own `.percolator.local.json` they need trust. In the app they are in the project's settings, under **Landing**. You can also set them for all projects in the global file.

| Key | Type | Meaning |
| --- | --- | --- |
| `method` | `"queue"`, `"pullRequest"` or `"none"` | Through the merge queue, through a pull request the agent opens, or left to you. Unset, the first landing asks. A value Percolator doesn't know counts as `none`. |
| `when` | `"asked"` or `"finished"` | Land when you ask, or once the work is finished and checked. `asked` by default. `finished` in the shared file only suggests it: each person turns it on for themselves. |

## Merge queue

`mergeQueue`: how the project's [merge queue](/percolator/docs/guides/merge-queue/) checks work and what follows a landing. `verify` and `landed` are commands and need your approval. The shared file's values are read from the branch work lands on, as it is on the remote, never from your project folder or a session's branch. In the app they are in the project's settings, under **Merge Queue**.

| Key | Type | Meaning |
| --- | --- | --- |
| `verify` | string | Must succeed before anything is pushed. It replaces the command you approved, and agents can't propose another. |
| `landed` | string | Runs after each landing, at the landed commit. It can run twice for one landing, so make that safe. |
| `updateProjectFolder` | boolean | Whether your project folder is [brought up to date](/percolator/docs/guides/merge-queue/#keep-the-project-folder-up-to-date) with the branch after a landing. On by default. |

## Agent

`agent`: defaults for every agent in the project.

| Key | Type | Meaning |
| --- | --- | --- |
| `model` | string | Model for new agents. |
| `effort` | string | Effort level. Checked against the agent's provider when it starts. |
| `permissionMode` | string | Permission mode for new agents. Needs trust. |
| `appendSystemPrompt` | string | Text added to the agent's system prompt. Needs trust. |
| `env` | object of strings | Environment variables for agents. Needs trust. |
| `idleTimeoutSeconds` | number | Seconds an agent process may sit without a turn before it is retired. Default 900, at least 30. |
| `idleCompaction` | boolean | Compact an idle conversation shortly before its prompt cache expires. On by default. |
| `autoCompactAfter` | number, 100000 to 1000000 | Context size, in tokens, at which a finished turn queues a compaction. Default 400000. 0 turns it off. |
| `autoResumeOnLimit` | boolean | After a usage limit with a known reset time passes, queue one "continue" prompt. Off by default. |
| `historyAccess` | `"host"`, `"project"` or `"off"` | What an agent's history search and read tools can reach. `host` by default. Global only. `host` reaches every session on this Mac, `project` the agent's own project, `off` nothing. A value the file gets wrong counts as `off`. |

## Terminals

`terminals` is a list of named terminals for the project. Without it a project has one terminal, `zsh`. Each entry has:

| Key | Type | Meaning |
| --- | --- | --- |
| `name` | string | The terminal's name. |
| `command` | string | What it runs. Needs trust. |

## Env

`env` is an object of environment variables for the project. Needs trust.

## Appearance

`appearance`

| Key | Type | Meaning |
| --- | --- | --- |
| `tint` | string | The project's colour, a hex value. |
| `icon.symbol` | string | The name of an SF Symbol to use as the project's icon. Set only one of `icon.symbol`, `icon.emoji` and `icon.image`. |
| `icon.emoji` | string | One emoji to use as the project's icon. |
| `icon.image` | string | A path to an image in the repo to use as the icon. |

When you add a project, Percolator takes its name and icon from its files: the display name of its Xcode app, else `productName` in `package.json`, else the folder's name (`my-app` becomes My App), and the best icon it finds in the project. It leaves out apps and images that belong to something else, such as dependencies, helper tools, samples and backups, so a project can also have no icon. Both stay on this Mac, and nothing is written to the project. An icon set in `.percolator.json` is used instead of the one found, and a name or icon you set is used instead of any other. Both then follow the project: when its files name the app differently or its icon changes, Percolator shows that a few seconds later. Only the project's own folder counts, never a session's worktree. A name or icon you set yourself is never replaced.

To change these in the app, choose Edit Project… in the project's menu in the Mac sidebar, or click Edit… in Project Settings…. On iPhone and iPad, open the project's settings and tap its name. You can change the project's name, color and icon there, and each choice applies at once. Under the name and the icon it says where each comes from, such as `productName` in `package.json`, or that you set it. Choose Use Automatic to go back to the project's own. The Image tab shows the images it finds in the project. On the Mac you can also choose a file or drop one there.

## Claude

`claude`: global only.

| Key | Type | Meaning |
| --- | --- | --- |
| `binaryPath` | string | Full path (absolute or starting with `~`) to the `claude` program, if Percolator does not find it on its own. |
| `settings` | object | Maps a folder (a path or `~/...`) to a Claude settings file. Percolator passes the file to Claude for projects inside the folder. The longest matching folder wins. |
| `model`, `effort`, `permissionMode` | string | Defaults for new Claude agents, below every `agent` setting. |

## Codex

`codex`: global only.

| Key | Type | Meaning |
| --- | --- | --- |
| `binaryPath` | string | Full path (absolute or starting with `~`) to the `codex` program. |
| `model`, `effort`, `permissionMode` | string | Defaults for new Codex agents, below every `agent` setting. |

## Remote

`remote`: global only. Lets your iPhone and other Macs reach this Mac. Off unless you turn it on. See [Remote Macs](/percolator/docs/guides/remote-macs/).

| Key | Type | Meaning |
| --- | --- | --- |
| `enabled` | boolean | Turn the listener on. Default `false`. |
| `bind` | list of addresses | Addresses to listen on. Empty by default. |
| `port` | number, 1 to 65535 | The port. Default 7777. |
| `invitationOnly` | boolean | Only devices you invited can pair. Default `false`. |
| `networks` | list | Networks to listen on besides `bind`, each `tailscale` or a CIDR range such as `192.168.1.0/24`. |

## Link previews

`linkPreviews`: global only.

| Key | Type | Meaning |
| --- | --- | --- |
| `generic` | boolean | Set to `false` to stop fetching previews for ordinary links. |
| `ghBinaryPath` | string | Absolute path to `gh`, if it is not on your `PATH`. |

## Xcslot

`xcslot`: global only. The [build queue](/percolator/docs/guides/build-queue/).

| Key | Type | Meaning |
| --- | --- | --- |
| `shims` | boolean | Queue `xcodebuild`, `swift` and `xcrun` from agents and terminals. Default `true`. |
| `simIsolation` | boolean | Give each checkout its own simulators for test runs. Default `true`. |
| `simIdleShutdownMinutes` | number, 0 to 1440 | Minutes a booted session simulator may sit unused before it shuts down. Default 20. 0 turns it off. |
| `simBootCap` | number, 0 to 64 | How many booted simulators to keep. Unset is automatic: one per 8 GB of memory, at least 4. 0 turns the cap off. |

## Browser

`browser`: global only.

| Key | Type | Meaning |
| --- | --- | --- |
| `sleepTabs` | boolean | Put hidden [browser tabs](/percolator/docs/guides/browser-and-simulator/#sleeping-tabs) to sleep to free memory. Default `true`. Change it in Settings > Agents. |
| `issueSection` | boolean | Show an issue's session [in its GitHub page](/percolator/docs/guides/browser-and-simulator/#the-session-in-a-github-issues-page) in browser tabs. Default `true`. Change it in Settings > Agents. |
| `memoryLimitGB` | whole number, 0 to 256 | How many GB browser pages may use together before hidden tabs sleep. Unset is automatic: one eighth of the Mac's memory, from 2 to 8 GB. 0 is no limit. Change it in Settings > Agents. |

## Simulators

`simulators`

| Key | Type | Meaning |
| --- | --- | --- |
| `services` | object of booleans | Maps a simulator service to `true` (keep running) or `false` (turn off) on a checkout's private simulators. Unset uses the default: on when one of the project's entitlements needs the service (push notifications excepted), else the built-in default. Merged per service across all layers. A worktree uses its own `.percolator.json` and the project root's `.percolator.local.json`. Change them in Settings > Simulators > Simulator services. |
| `muteDuringTests` | boolean | Mute a checkout's private simulators, and their copies for parallel testing, while a test run uses them. On by default. Change it in Settings > Simulators or in the project's settings. |

## Attachments

`attachments`

| Key | Type | Meaning |
| --- | --- | --- |
| `imageSize` | `"original"`, `"large"`, `"medium"` or `"small"` | How large attached images are sent. Larger sizes fit the long edge to 2048, 1568 or 1024 pixels. `original` sends the image as is. The default is `large`. |

## Disk

`disk`

| Key | Type | Meaning |
| --- | --- | --- |
| `lowSpace` | number | Free space, in GB, below which Percolator reclaims disk. Unset is the larger of 50 GB and one twentieth of the disk. 0 turns it off. Global only. |
| `idleBuildHours` | number | Hours a session's worktree may sit idle before Percolator deletes its build output. The default is 24. 0 turns it off. Global only. |
| `buildLimit` | number | The most space, in GB, the build output of all worktrees may take. Past it, Percolator deletes the builds unused the longest. Unset is the larger of 50 GB and one eighth of the disk. 0 is no limit. Global only. |
| `disposable` | list | Rules for ignored files Percolator may delete in a checkout. Project files only. |
| `disposable[].glob` | string | A path relative to the checkout, matched one folder at a time. No `**`. |
| `disposable[].keep` | number | Keep the newest N matches. |
| `disposable[].olderThanDays` | number | Delete only matches older than this. |

Set `keep`, `olderThanDays` or both. A rule that would delete every match is refused, and so is an absolute path or one with `..`. Only files git ignores are ever deleted.

Some ignored files are never deleted, whatever a rule says:

- Files named `.env` or `.env.*`. One deep inside a folder that a rule deletes, such as a package in `node_modules`, goes with the folder.
- What [`worktrees.setup`](#worktrees) copies or links into new worktrees, anything inside it, and any folder that holds it.

A rule that names one of these directly is refused. A broader rule that also matches one is accepted and skips it. If Percolator can't read one of the settings files, it deletes nothing in that project. Any other ignored file can go, even one you can't rebuild, so name build output only.

On the Mac, the same list is **Cleanup Rules** in a project's settings. Agents can read and change it with the `project_settings` tool. Either way, a list with a rule that isn't valid, or with more than 32 rules, is refused and nothing is written. Both also list the files your rules match but never delete. Cleanup rules apply without your trust, because they can only delete ignored files.

## Host

`host`: global only.

| Key | Type | Meaning |
| --- | --- | --- |
| `name` | string | The name this Mac shows to other devices. Default is the Mac's computer name. |
| `keepAwake` | boolean | Stop the Mac from sleeping on idle while an agent works. Default `true`. |

## Push

`push`: global only. Notifications to your iPhone. See [Notifications](/percolator/docs/guides/notifications/).

| Key | Type | Meaning |
| --- | --- | --- |
| `relays` | list of https addresses | The relays this Mac may send through. Unset uses Percolator's own relay. An empty list sends nothing. |
| `awayAfterMinutes` | number, 1 to 60 | Minutes since your last input after which you count as away from your Macs. Default 2. |
| `lockCountsAsAway` | boolean | Count a locked screen as away. Default `true`. |

## UI tests

`uiTests`: where the build queue runs a project's Mac UI tests. See [Build queue](/percolator/docs/guides/build-queue/).

| Key | Type | Meaning |
| --- | --- | --- |
| `vm` | boolean | `false` keeps the project's Mac UI tests off the UI-test virtual machine. |
| `screen` | boolean | `false` keeps them off this Mac's screen when no virtual machine can run them. |

## Panels

`panels.<panel name>`, in the global file or a project's. In a project it applies to the panel of that name the project
uses. A project's own panel never uses the global file's values.

| Key | Type | Meaning |
| --- | --- | --- |
| `refresh` | `"backoff"`, `"always"` or `"paused"` | How the panel's tabs refresh while hidden, overriding the panel's own choice. Any other value is dropped. |
| `every` | whole seconds, 10 to 86400 | How often the panel refreshes, overriding the panel's own interval. Any other value is dropped. |
| `props.<prop>` | any value but `null` | The value of one of the panel's [props](/percolator/docs/guides/panels/#props), instead of its default. One that doesn't fit the prop is ignored and the next layer's applies. In a project file it needs trust. |

You rarely edit these by hand. **Settings > Panels** lists the panels on a host: the bundled ones and your own in
`~/.percolator/panels`, noting a bundled panel that one of yours replaces. A project's own panels, from
`.percolator/panels` in its folder, are under **Panels** in the project's settings, where you can also approve one that
waits for approval. Below them are the host's panels as that project uses them: set a prop or the refresh there and only
that project changes. A host panel's page names the projects with their own settings for it. Each panel's page shows where it comes from and where its folder is, lists what its buttons can do (its
[capabilities](/percolator/docs/guides/panels/#capabilities)), edits its props, sets how it refreshes while hidden and how
often, lists the sites you let its [images](/percolator/docs/guides/panels/#images) load from, with Remove, and shows its last run with
its output and any warnings. A bundled panel's page also has
**Customize**, and your copy's page **Compare** and **Reset to Bundled**; see
[Customize a bundled panel](/percolator/docs/guides/panels/#customize-a-bundled-panel).

Some props offer a menu of choices that the panel's own program lists when the page opens. **Other…** takes a value that isn't
listed, and if the list can't load the page says why, with **Retry**, and shows a text field.

A panel's tab opens the same settings: **Settings…** in its menu, or a button the panel offers. In a project, **Save changes
to** picks the file: **Only Me** writes `.percolator.local.json`, **Shared** writes `.percolator.json` and **This Mac** writes
the global file. Each row says where its value comes from, and **Reset** removes the key from the file you are changing.

Settings for a panel that was
removed or renamed are kept: the Panels page lists them under **Settings for missing panels**, with Remove.
