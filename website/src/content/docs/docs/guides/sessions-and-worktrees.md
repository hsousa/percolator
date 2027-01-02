---
title: Sessions and worktrees
description: How sessions use your project folder or a git worktree, what a project's own workspace is for, and how worktrees are set up, reused, forked and archived.
sidebar:
  order: 1
covers:
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/ProjectSettings.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/SessionManager+WorktreePool.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/SessionManager+Setup.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/SessionManager+ProjectSetup.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/ProjectSetupPrompt.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/SessionManager+SetupCheck.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/ProjectSetupFiles.swift
  - packages/PercolatorClient/Sources/PercolatorClient/DaemonStore+ProjectSetup.swift
  - packages/PercolatorUI/Sources/PercolatorUI/ProjectSetup/*
  - packages/PercolatorUI/Sources/PercolatorUI/Palette/ForkSession/*
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/OpeningRegion.swift
  - apps/mac/Sources/Shell/TabBar.swift
  - packages/PercolatorUI/Sources/PercolatorUI/TabCloseConfirmation.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Palette/RenameAgent/*
  - packages/PercolatorUI/Sources/PercolatorUI/ProgramIcons/ProgramIcon.swift
  - apps/mac/Sources/Shell/WorktreePoolSection.swift
  - apps/mac/Sources/Shell/WorktreeSetupSection.swift
  - apps/mac/Sources/Shell/DefaultWorkspaceSection.swift
  - apps/mac/Sources/Settings/IssuePromptHostSection.swift
  - apps/ios/Sources/Shell/IssuePromptSections.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Palette/NewSession/WorkItemDrafts.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/IssuePrompt.swift
  - apps/mac/Sources/Settings/SessionNamingPane.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Sidebar/Spaces/*
  - apps/mac/Sources/Shell/SpaceStrip.swift
  - apps/mac/Sources/Shell/SpaceSheets.swift
  - apps/mac/Sources/Shell/SpaceGestures.swift
  - apps/ios/Sources/Shell/SpaceChips.swift
  - apps/ios/Sources/Shell/SpaceSheets.swift
  - apps/ios/Sources/Shell/SpacePan.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Palette/Plugins/SpacesPalettePlugin.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/SessionManager+ProjectWorkspace.swift
  - packages/PercolatorClient/Sources/PercolatorClient/ProjectOverviewTab.swift
  - packages/PercolatorClient/Sources/PercolatorClient/ProjectPageModel.swift
  - apps/mac/Sources/Shell/ProjectPage.swift
---

A session is one place where an agent works, with its own transcript, terminals and tabs. A project can have as many sessions as you like, and they run side by side.

## Project folder or worktree

A session works in one of two places.

- **Project folder.** The agent works directly in your project. Use this for quick questions or when you want to watch changes land in your own checkout. Projects that are not git repositories always use this. If the project uses the [merge queue](/percolator/docs/guides/merge-queue/#keep-the-project-folder-up-to-date), Percolator brings this folder up to date after a landing, once nothing is running in it.
- **Worktree.** The agent works in its own git worktree on its own branch. Several agents can edit the same project without touching each other's files or yours.

Choose between them in the workspace menu of the New Session sheet. The default is a new worktree for git projects. Change it per project in Project Settings… under New Sessions › Workspace. You can also start a session on an existing branch that is not checked out anywhere else.

A new worktree starts from your project's default branch. Percolator fetches the remote's copy first when it can, and uses your local branch instead if it holds commits the remote does not. You can pick another base branch in the workspace menu.

## The project's workspace

Every project has one workspace of its own, for work that belongs to the project and not to one branch. Use it for a chat that plans work and starts sessions, a terminal with your dev server, or a browser tab on the project's board. It is there from the moment you add the project.

Select the project in the sidebar to open it. It has the same [regions and tabs](#layout-regions-and-tabs) as a session, and they are still there after you restart Percolator. You can open several chats in it, as you can [in a session](#several-agents-in-one-session).

The workspace works in the project folder, like a project folder session. These are the differences:

| | Project's workspace | Project folder session |
| --- | --- | --- |
| How many | One per project, always there | As many as you start |
| Where you find it | Behind the project's name in the sidebar | In a row of its own under the project |
| Name | The project's | Its own, and you can change it |
| When you are done | Close its chats and tabs. It goes only when you remove the project | Archive it |
| Fork | Not available | Available |

Use a project folder session for one task that you finish and archive. Use the workspace for what you come back to.

The project's row in the sidebar shows what the workspace's agents are doing or need, such as working or waiting for you. There is no icon while they rest.

### Overview

Overview is always the workspace's first tab, and it can't be closed or moved. It shows:

- An offer to [set the project up with an agent](#set-up-a-project-with-an-agent), while nothing is set.
- The project's folder and branch, how many live sessions and worktrees it has, and the defaults for new sessions.
- The project's [merge queue](/percolator/docs/guides/merge-queue/), once you have used it.
- The chats you closed in the workspace, and the project's archived sessions.

On the Mac, **Settings** and **New Session** are at the top. Settings opens in a tab, which you can close.

### Close and reopen a chat

Closing a chat's tab closes its agent and keeps the conversation. Overview lists it under **Closed Chats**, with the last one you closed first. Choose **Reopen** to bring back its tab and conversation.

### Work across several projects

To have one agent work on several projects at once, add the folder that holds them as a project of its own. For example, add `~/Code` to work on `~/Code/app` and `~/Code/server` together. Chats in its workspace work in that folder, so they can reach every project inside.

Two things differ from working in each project:

- Agents there edit the checkouts directly, on whatever branch each one is on. They don't get a worktree of their own, so avoid editing the same files at the same time.
- The merge queue of a project inside doesn't see that an agent is working there from the outer folder. It can [update that project's folder](/percolator/docs/guides/merge-queue/#keep-the-project-folder-up-to-date) in the middle of the agent's work. It still leaves a folder with uncommitted changes alone.

## Sessions from an issue

When you [start a session from an issue](/percolator/docs/guides/browser-and-simulator/#start-a-session-from-an-issue) in the browser, New Session shows the issue above the message and fills the message in. By default it says:

```text
Work on #42: The issue's title
https://github.com/acme/widgets/issues/42
```

The title of a GitHub issue comes from the `gh` command. If `gh` isn't installed or takes more than two seconds, New Session opens without the title. The title of any other issue comes from its open page, so there is none when you start from a link or a board.

Each issue has its own draft, so what you were typing in New Session stays as it was. If you edit the message, it is kept when you change the project or open the issue again.

To change the text for every project, edit **Issue prompt** in Settings > Agents. To change it for one project, edit it in Project Settings… under New Sessions, for only you or shared with everyone who uses the project. These placeholders are filled in:

| Placeholder | GitHub, GitLab and Forejo | Linear and Jira |
| --- | --- | --- |
| `{n}` | `42` | `ENG-123` |
| `{ref}` | `#42` | `ENG-123` |
| `{repo}` | `acme/widgets` | Empty |
| `{title}` | The issue's title | The issue's title |
| `{url}` | The issue's address | The issue's address |

For example, `/fix {n}` runs your own `/fix` command on the issue. An empty text goes back to the default.

## The worktree pool

Creating a git worktree and building in it from scratch is slow. Percolator keeps worktree folders around and reuses them, so build caches stay warm.

- When you archive a worktree session, its folder goes back to the pool instead of being deleted. Its changes are cleared and the branch is released.
- The next new session picks the most recently released folder.
- Folders are named `ptr-01`, `ptr-02` and so on. A folder name tells you nothing about its session.

Reuse is on by default. Project Settings… has a Worktree Pool section. Reuse Worktrees turns it on or off. Free Worktrees Kept and Prune After Days Unused set the limits below. Wipe on Reuse sets the `wipe` patterns. In the Pool shows what the pool holds, and Empty Pool… deletes the free folders.

By default Percolator keeps up to four free folders per project and removes a free folder that has gone unused for seven days. A free folder is never one that a live session is using.

You can set the same options in `.percolator.json`:

```json
{
  "version": 1,
  "worktrees": {
    "reuse": {
      "enabled": true,
      "maxFree": 4,
      "idleDays": 7,
      "wipe": ["*.profraw"]
    }
  }
}
```

`wipe` lists ignored files that are deleted each time a folder is reused. Everything else that git ignores, such as `node_modules` or build output, is kept on purpose.

To delete old build output that piles up, add Cleanup Rules in Project Settings…, such as keeping only the five newest test reports. They apply to the project folder and its worktrees. See [Disk](/percolator/docs/reference/settings/#disk).

Set `"reuse": false` to give every session a fresh worktree that is deleted when you archive the session.

`worktrees.directory` sets the folder that holds a project's worktrees. It accepts `~` and `{project}`. In a project file it needs your trust, like commands do: see [Trust](/percolator/docs/reference/settings/#trust). A folder inside a hidden folder of your home, or inside another project, is refused.

## Set up and tear down a worktree

A fresh worktree has none of your ignored files. Setup puts them in place before the agent starts. Project Settings… has a Worktree Setup section with Copy Files, Link Folders, Teardown Command and Wait for Setup. `.percolator.json` has the same keys:

```json
{
  "version": 1,
  "worktrees": {
    "setup": {
      "copy": [".env", "config/*.local"],
      "link": ["node_modules"],
      "command": "npm ci",
      "wait": true
    },
    "teardown": {
      "command": "docker compose down"
    }
  }
}
```

- `copy` lists globs of git-ignored files to copy from the project folder, such as `.env`.
- `link` lists folders to link to the project folder's copy instead of copying them, such as `node_modules`.
- `command` runs in a Setup terminal in the new worktree.
- `wait` holds the first prompt until the setup command succeeds. In Project Settings… this is Wait for Setup. It is off by default.
- `teardown.command` runs before the worktree is removed, or before its folder is released to the pool.

Paths in `copy` and `link` are relative to the project and stay inside it.

Both commands run only after you trust the project's commands. Until then Settings shows "Not run until this project's commands are trusted." A command you type into Project Settings… on your own Mac runs without asking again. See [Trust](/percolator/docs/guides/agents/#trust-for-project-files).

To run setup again in a session, choose Run Setup Again from the Session menu.

### Set up a project with an agent

An agent can work out these settings for you. It needs a git repository.

1. Choose **Set Up Project** on the project's Overview. A chat opens in the project's workspace, with the project's default agent. Its first message is the instructions Percolator gives the agent.
2. The agent reads the repository, including setup files other tools left there, such as those of Conductor, Superset, Codex, Cursor and dev containers.
3. It asks you once which settings to save, with a reason for each, and who they are for. They are saved for you (`.percolator.local.json`) unless you choose everyone in the repository (`.percolator.json`, which you then commit).
4. If you accepted a command, review it on a Mac: choose **Review…** above the chat. It doesn't run until you trust it. On iPhone and iPad you can read that a command waits, but not approve it.
5. Once the command is trusted, the agent offers to test the setup. The test makes a throwaway worktree, copies and links the files, runs the command, and removes the worktree whatever the result. A command still running after 10 minutes is stopped. The test shows that setup works, not that your app starts.

Percolator refuses to save settings from this chat until you have answered the agent or written to it. The agent is told to change only Percolator's settings. Other improvements, such as a line for `.gitignore`, are only suggestions.

The offer is there while nothing but the project's icon or color is set. Dismiss it with its close button, and it is gone on all your devices. You can still start setup at any time, also to review the settings you have:

- Right-click the project in the sidebar (touch and hold it on iPhone and iPad) and choose **Set Up Project…**.
- Press `⌘K` and type "set up", or choose **Set Up Project…** in **Open…**.

### When setup breaks or goes out of date

The project's Overview tells you when its setup needs attention:

- **Worktree setup failed** or **A file to copy is missing**: the setup command failed in a new worktree, or a file to copy was in the project folder before and is gone. You can't dismiss this. It goes away when setup works again, for example after **Run Setup Again** succeeds or the file is back. Choose **Fix Setup…** to work on it with the agent.
- **Setup may be out of date**: a file the setup relied on, such as a lockfile, was added, removed or replaced, or another tool's setup file changed. Ordinary edits say nothing. Choose **Review Setup…**, or dismiss it. A dismissed change stays hidden on all your devices, and a later change shows again.

Both buttons open the setup chat with what happened. The agent proposes only what should be different, saves nothing until you accept, and a changed command needs your trust again.

Percolator looks at the project folder only, so a change in a worktree counts once it is in that folder. Settings you wrote yourself are only checked for what broke, because the agent never noted which files they rely on.

## Naming

You do not have to name sessions. Percolator names a new session from your first message. For a new worktree whose branch you did not name yourself, the branch is renamed to match. If your first message gives it nothing to go on, such as a bare `/command`, it names the session again after the agent's next replies.

If your first message only points to an issue, such as `#123` or `implement #123`, Percolator uses the GitHub CLI (`gh`) to read the issue and name the session after it.

Turn this off with Name sessions automatically in Settings › Session naming.

To rename a session yourself, use any of these:

- Rename… in the session's menu in the sidebar.
- Rename Session… in the Session menu.
- `/rename` in the message box. `/rename New title` sets the title directly.

## Fork a session

Forking starts a new session from a point in an existing conversation.

1. Choose Fork from Here on an agent reply, or type `/fork` to fork from the latest reply.
2. Give the fork a name.
3. Choose Same workspace, or New worktree and a branch name.

With Same workspace the fork works in the original's folder and branch. You cannot fork a session whose worktree folder has been removed.

## Several agents in one session

A session starts with one agent. You can add more, on the Mac, iPhone and iPad, and they work side by side in the same folder and branch.

1. Press `⌘T` and choose New Agent. On iPhone and iPad, tap the tab's title, then New Tab and New Agent.
2. Pick its provider, account, model and mode as you would for a new session.
3. Type its first message and press Return, or tap Send.

The agent opens in a tab of its own in the main region, with its own conversation, account and settings. No agent is the main one: you can close any of them, including the last. A session without agents keeps its files, terminals and other tabs, and New Agent adds one again.

A tab shows its provider's name while the agent is alone. With several, each gets a short title made from its first message, by the same model and settings that name sessions. If automatic naming is off, the tab shows the start of that message. To name one yourself, choose Rename… in its tab's menu (on iPhone and iPad, Rename Agent… in the title menu), or Rename Agent… in the command palette. Clear the name to go back to the automatic one.

An agent's tab always shows its provider's icon. A second icon, after the title, says what that agent is doing or needs: working, waiting for you, unread, stopped and so on. There is none while the agent rests. The session's row in the sidebar shows the most urgent of its agents: one that needs you comes first, then one that works.

Agents in one session share the same files, so two of them can edit the same file. To keep their work apart, use a session with its own worktree for each.

### Agents that add agents

An agent can add another agent to its own session, for example to split up work on the same branch or to get a review from another provider. It asks first, on the same card and with the same project setting as [child sessions](#child-sessions). The added agent opens in the side region, next to the agent that added it. If you moved earlier added agents to another region, new ones open there too. The agent that adds it can name it for what it does. The added agent never gets a looser permission mode than the agent that added it, and it can't add agents or start sessions itself.

Agents in one session can send each other messages. The one that added an agent hears when it reports, needs you or crashes, and it can close only the agents it added. You can prompt or close any of them yourself.

## Child sessions

An agent can start side-quest sessions of its own. A child gets its own worktree and runs its own agent. It reports back to the session that started it.

In the sidebar a child sits under its parent. When the parent is in another project, the child shows an arrow (↗) instead: click it to go to the parent. On the Mac, point at the arrow to see the parent's name, project and state.

Before a child starts, the agent declares a plan of what it wants to start. Project Settings… has an Agent Sessions section, "Agents start sessions", with two choices:

- After you approve their plan. This is the default. The session asks you to allow the plan.
- Without asking.

Each project can differ. If you archive a parent that still has running children, Percolator asks whether to keep them running or archive them too.

See [Agents](/percolator/docs/guides/agents/) for the tools agents use to do this.

## Archive a session

Archive a session when you are done with it.

1. Choose Archive in the session's menu in the sidebar, or type `/archive` in the message box.
2. If the session has work that is not safe, Percolator tells you before it acts: uncommitted changes, or a branch that is not merged and would be deleted. Archive Anyway or Discard Changes and Archive proceeds. Otherwise cancel and save your work first.

If the session's work is in the [merge queue](/percolator/docs/guides/merge-queue/), Percolator asks what to do with it. **Archive When Landed** archives the session once its work has landed. **Remove from Queue and Archive** archives it now, and the work doesn't land.

Archiving stops the session's agents and terminals. A worktree's folder is released to the pool, or removed if reuse is off. A branch that Percolator created is deleted when it is merged. When the folder goes back to the pool, an unmerged branch is kept. A branch you made yourself is never deleted.

Archived sessions are listed on the project's [Overview](#overview) under Archived Sessions. Choose Restore to bring one back. Restoring checks the branch out again.

## Spaces

Spaces keep the parts of your work apart, such as Work, Home and a side project. The Mac sidebar and the sessions list on iPhone and iPad show one space at a time, so you see only the projects you are busy with. Sessions in the other spaces keep running, and their space's icon shows when one needs you.

Spaces are one of the levels that hold your work:

- **Host.** The Mac that runs your projects. Each host has its own spaces, and a space can't hold projects from two hosts. Every Mac, iPhone and iPad connected to a host sees the same spaces.
- **Space.** A set of projects you look at together. Every project is in exactly one space. A host starts with one, Main, which holds all its projects.
- **Group.** An optional heading over some projects in a space. Use groups to sort projects you want to see at the same time, and spaces for projects you don't.

### Add a space

To add a space, click the host's name at the top of the Mac sidebar, or tap the host button on iPhone and iPad, and choose New Space…. Give it a name, a color and an icon. The color can be one of the presets or any color you pick. The icon is the first letter of the name, a symbol or an emoji. Search the lists, or type the name of any SF Symbol or any emoji.

### Use spaces on the Mac

With two or more spaces, a row of icons appears under the host's name on the Mac:

- **Switch.** Click an icon to show that space. The session or project you last had open there comes back.
- **Switch without the icons.** On the Mac, press Control-1 to Control-9 for a space by its position. Swipe sideways with two fingers over the sidebar to go to the space beside it: the list follows your fingers, and goes back if you let go early. A mouse's back and forward buttons do the same there. You can also type a space's name in the command palette (Command-K).
- **See what needs you.** An orange number counts the space's sessions waiting for you. A blue dot means a session has something you haven't read.
- **Move projects.** Drag a project or a group onto an icon, or choose Move to Space in its menu. A group takes its projects along. The command palette has Move Project to Space… for the project you are in. New groups go to the space you are in, and so do new projects unless you choose another space at the bottom of Add Project.
- **Reorder.** Drag an icon along the row.
- **Find anything.** The command palette searches every space and names the space in its results. Opening a session from there, a notification or a link shows its space.
- **Edit or remove.** Right-click an icon and choose Edit Space… or Remove Space….

macOS can use Control-1 to Control-9 to switch its own desktops. If a key switches desktops instead, turn it off in System Settings › Keyboard › Keyboard Shortcuts › Mission Control.

Each window remembers which space it shows, so two windows can show different ones.

### Use spaces on iPhone and iPad

With two or more spaces, a row of chips appears above the sessions list. The current chip shows the space's name, and the others show only their icon.

- **Switch.** Tap a chip, or swipe the list sideways to go to the space beside it: the list follows your finger, and goes back if you let go early. When the list is beside the session, the session or project you last had open there comes back. When the list fills the screen, it stays open.
- **Move projects.** Touch and hold a project or a group and choose Move to Space.
- **Choose where a new project goes.** Add Project uses the space you are in. Tap the space at the bottom to choose another.
- **Edit, reorder or remove.** Touch and hold a chip and choose Edit Space…, Move Left, Move Right or Remove Space….

The search field above the list searches the current space. Opening a session from a notification or a link switches to its space. The command palette searches every space, switches to a space by name and moves projects between spaces.

### Remove a space

An empty space goes at once. When you remove a space that has projects, Percolator asks what to do with all of them:

- **Move projects to another space.** Nothing stops, and the projects keep their sessions. Percolator suggests the space beside the one you remove.
- **Remove projects from Percolator.** This stops the running work the question names and deletes the projects' sessions and history from Percolator. Files and worktrees stay on disk. If a project can't be removed, the space stays with what is left.

The last space can't be removed.

## Layout: regions and tabs

A session's tabs sit in three regions.

| Region | Holds by default |
| --- | --- |
| Main | The agent, Settings, a project's Overview |
| Side | Diff, Files, Tasks, browser, simulator and preview tabs |
| Bottom | Terminals |

A new tab opens where its kind belongs. A tab that is already open stays where it is. A second browser, simulator or preview tab opens beside the first.

A terminal's tab shows the icon of the program running in it, such as Neovim, Docker or an agent's command line tool. Point at the tab to see the program's name. On iPhone and iPad, the icon is in the title and in the title menu's list of tabs. At the shell prompt, and for programs Percolator has no icon for, the tab shows the plain terminal icon.

Drag a tab to move it between regions. Toggle the side region with Toggle Side Region (`⌥⌘S`) and the bottom region with Toggle Bottom Region (`⌘J`). Next Tab and Previous Tab are `⌥⌘]` and `⌥⌘[`.

To give the regions the whole window, choose Hide Sidebar in the View menu (`⌃⌘S`). Drag the sidebar's edge to resize it, and double-click the edge to go back to the standard width.

A [panel](/percolator/docs/guides/panels/)'s tab menu also has Refresh and Settings…, which edits the panel's props and how often it refreshes.

To close a tab, point at it and click the close button at its left edge, or middle-click the tab. The tabs keep their width until you move the pointer off the tab bar, so you can close several in a row by clicking in the same place. `⌘W` closes the tab you are in, and `⇧⌘W` closes the window. Closing an agent's tab closes the agent. If it is still working, or has background tasks running, Percolator asks first and then stops that work. Its conversation is kept. It also asks before closing a browser or simulator tab with [notes](/percolator/docs/guides/browser-and-simulator/#notes-on-a-page) you haven't sent, because they are deleted with the tab. On iPhone and iPad, choose Close Agent or Close Tab in the title menu.

Reopen Closed Tab (`⇧⌘T`) brings back the last tab you closed in this window's session, in the same place. A browser tab comes back on its last page. A terminal comes back as a new shell, or a new run of its preset, because closing it ended its process. An agent comes back with its conversation, and messages still in its queue wait until you resume it. The list of closed tabs is forgotten when you quit.

To bring back an agent you closed earlier, or on iPhone and iPad, search the palette for something said in its conversation and pick the result. The agent opens again at that message. This works until you archive the session; restore an archived session first.

The region with keyboard focus has the brighter tab titles; in the others, titles are grey and the selected tab is fainter. A region's only tab has no highlight. Click in a region to focus it, or move with `⌃⌘` and an arrow key: `⌃⌘←` and `⌃⌘→` between the left regions and the side region, `⌃⌘↑` and `⌃⌘↓` between the main and bottom regions. A hidden region is skipped with a beep.

Each Mac keeps its own tab selection, window sizes and sidebar state. The layout of tabs itself belongs to the session, so another device sees the same tabs.

New tabs: Open… (`⌘T`, in the region you are in), which also has New Agent, New Terminal, New Browser Tab, New Simulator Tab, Show Diff (`⌘D`), Show Files (`⇧⌘E`) and Show Tasks. See [Browser and simulator](/percolator/docs/guides/browser-and-simulator/).
