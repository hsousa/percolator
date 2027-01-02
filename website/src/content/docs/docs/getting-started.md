---
title: Getting started
description: Install Percolator, add a project, and start your first agent session.
covers:
  - packages/PercolatorUI/Sources/PercolatorUI/Palette/NewSession/*
  - packages/PercolatorUI/Sources/PercolatorUI/Palette/AddProject/*
  - packages/PercolatorUI/Sources/PercolatorUI/Commands/AppCommandRegistry+BuiltIn.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Palette/Plugins/OpenPalettePlugin.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/OpeningRegion.swift
  - apps/mac/Sources/Shell/RegionTabBar.swift
  - apps/mac/MenuBar/MenuBarContent.swift
  - packages/PercolatorClient/Sources/PercolatorClient/GitRemoteRoute.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Git/ProjectCloner.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Sessions/SessionManager+ProjectRequests.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Git/ProjectCreator.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Files/HostRepositoryFinder.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Files/UsedRepositoryFinder.swift
---

Percolator is a native Mac app that runs coding agents, such as Claude Code and Codex, in sessions. Each session has its own transcript, terminals, files and diff. This page takes you from download to a running agent.

## Requirements

- A Mac with Apple silicon, running macOS 27 or later.
- At least one coding agent installed and signed in on the Mac: Claude Code (`claude`) or Codex (`codex`).
- For projects that use worktrees: a git repository.

## Install

1. [Download the latest build](https://percolator.updates.butitworks.com/Percolator.dmg).
2. Open the disk image and drag Percolator to Applications.
3. Open Percolator from Applications.

Percolator keeps itself up to date. You can also choose Check for Updates… from the Percolator menu.

### The background service

Percolator is two parts. The window you see is a client. The work happens in a background service called `percolatord`, the daemon. It owns your projects, sessions, agents, terminals and git. The app starts it for you.

Because the daemon runs on its own, your agents keep working when you close the window. A menu bar item shows how many sessions are waiting on you. To stop the service, choose Quit Daemon… from that menu bar item. If the window is still open afterwards, it offers Start Daemon.

## Add a project

A project is a folder, usually a git repository.

1. Choose Project… from the sidebar's `+` menu, or press `⌘K` and choose Add Project….
2. Pick the folder. The list opens beside the project you used last.
3. With two or more [spaces](/percolator/docs/guides/sessions-and-worktrees/), the bottom of the step shows the space the project goes in. Click or tap it to choose another.
4. Click or tap Add.

The project appears in the sidebar, with the name and icon of the app it holds when Percolator finds them, else the name of its folder. You can change both with Edit Project… in its menu. A new project has no sessions yet.

If the folder isn't a repository but holds some, Percolator lists them at the bottom of the step, all selected. Clear the ones you don't want, then click or tap Add 3 Projects (or however many are selected). Each becomes a project of its own, with its own worktrees and diffs. To keep them together, choose Add the Folder as One Project instead. Repositories that already are projects aren't listed.

If you already use Claude Code or Codex on the Mac, choose **Used with agents** at the top of the places. It lists the git repositories that have conversations and aren't projects yet, with how many there are and when the last one was, most recent first. Select the ones you want, then click or tap Add. Nothing is selected for you, and the place isn't there when there is nothing to suggest. Percolator reads only where each conversation ran and when, on that Mac, never what was said. Repositories in folders macOS protects, such as Documents, are left out until you choose Look There Too, because macOS may ask for permission on that Mac.

Percolator warns you at the bottom of the step when you pick a folder that is risky as a project. You can still add it.

- **Your home folder, or a folder that contains it.** Agents in the project could read and change everything in it, including your other projects and private files.
- **A folder that syncs with iCloud.** This is iCloud Drive, and Desktop and Documents when they sync. Agents' edits are uploaded as they work, and syncing can cause conflicts or slow builds.

### Clone a repository

When the repository isn't on the Mac yet, Percolator can clone it and add it as a project in one step.

1. Open Add Project, then choose Clone at the top.
2. Type or paste a git URL, or `owner/repo` for a repository on GitHub.
3. Check where it goes. Click or tap the location to choose another folder, or to type the path of a new one.
4. Click or tap Clone.

You see how far the clone is and can cancel it. You can also close the palette: the clone goes on, and the project appears in the sidebar when it's done. A clone that fails or is cancelled leaves nothing behind. Submodules aren't cloned.

Percolator clones on the Mac you add the project to, with that Mac's own git sign-in and SSH keys. It never asks for a password, and it refuses an address that contains one. If the server doesn't accept the sign-in, Percolator tells you what to run on that Mac. For GitHub that is:

```sh
gh auth login
gh auth setup-git
```

### Create a new project

To start something new, let Percolator make the folder and the git repository.

1. Open Add Project, then choose New at the top.
2. Type a name. It's the name of the project and of its folder.
3. Check where it goes. Click or tap the location to choose another folder, or to type the path of a new one.
4. Click or tap Create.

The repository starts with an empty first commit, so you can create worktree sessions right away. To make a plain folder instead, turn off Git repository. A project without git has no worktrees, diffs or merge queue.

Git needs to know who you are for that first commit. If it doesn't, Percolator says so and creates nothing. Run this on the Mac the project goes on, then click or tap Create again:

```sh
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
```

### When an agent asks for a project

Agents can't add projects themselves, but they can ask you to. A card appears in the agent's chat when it wants a folder added, a repository cloned or a new project created. It shows what the project is, where it goes, and the agent's reason in its own words. The agent keeps working, and the card waits until you answer.

Change the space or the location first if you like, and the name of a new project. Then choose Allow or Deny. The agent is told what you decided.

Allow adds that one project and nothing more. Sessions in it still follow the project's own approval setting, and its commands wait until you trust them.

### Set up the project

Percolator works without any project settings. For a git repository, an agent can suggest the ones worth having: what a new worktree must run or copy before it can build, and which build output can be cleaned up.

Select the project in the sidebar and choose **Set Up Project** on its Overview. The agent reads the repository, suggests settings with a reason for each, and saves only what you accept. See [Set up a project with an agent](/percolator/docs/guides/sessions-and-worktrees/#set-up-a-project-with-an-agent).

### Open a project from a link

A script or a web page can open a project by its git remote:

```text
percolator://open?remote=acme/widgets
```

`remote` can be `owner/repo`, the repository's URL, or the address of a GitHub issue or pull request. Percolator opens the project that holds the repository. If several do, you pick one, and if none does, Percolator offers to clone it.

## Create a session

A session is one place where an agent works. It is either the project folder itself or its own git worktree. See [Sessions and worktrees](/percolator/docs/guides/sessions-and-worktrees/) for the difference.

1. Press `⌘N`, or choose New Session… from the File menu.
2. Check the project and workspace at the top of the sheet. Each is a menu. The workspace is the project's default, the project folder, a new worktree or an existing branch. Choose what you want from the workspace menu.
3. Type what you want the agent to do.
4. Check the settings chip under the message box. It shows the model and opens a menu for Model, Effort and Permissions. See [Agents](/percolator/docs/guides/agents/) for what they do.
5. Send the message.

The session starts, the agent begins working, and Percolator names the session from your first message.

To start it in the background, press `⌘Return` instead. The session appears in the sidebar and you stay where you are. You can also right-click the send button (touch and hold it on iPhone and iPad) and choose **Start in Background**.

:::tip
To use another provider or account, pick it at the top of the settings chip's menu, or press `⌘K` and choose Provider…. A provider that is not installed or not signed in is marked as unavailable. Settings › Agents has a Check Again button.
:::

## What is in a session window

A session window has three regions.

- **Main.** The agent's transcript and the message box. This is where you read what the agent did, answer its questions and approve what it asks to run.
- **Side.** Diff, Files, Tasks, browser, simulator and preview tabs open here, and so does an agent that another agent adds. Toggle it with Toggle Side Region (`⌥⌘S`).
- **Bottom.** Terminals open here. Toggle it with Toggle Bottom Region (`⌘J`).

The sidebar lists your projects and sessions, under the name of the Mac they are on. To keep many projects apart, put them in [spaces](/percolator/docs/guides/sessions-and-worktrees/#spaces). Hide or show it with Hide Sidebar in the View menu (`⌃⌘S`) or the button above it.

Useful actions, all in the Session menu or the command palette (`⌘K`):

| Action | Shortcut |
| --- | --- |
| Open a tab in the focused region | `⌘T` |
| Close Tab | `⌘W` |
| Reopen Closed Tab | `⇧⌘T` |
| Close Window | `⇧⌘W` |
| Show Diff | `⌘D` |
| Show Files | `⇧⌘E` |
| Next Session / Previous Session | `⇧⌘]` / `⇧⌘[` |
| Switch to one of the first nine [spaces](/percolator/docs/guides/sessions-and-worktrees/#spaces) | `⌃1` to `⌃9` |
| Move focus between regions | `⌃⌘` and an arrow key |

The palette also finds sessions, files, settings and every transcript by typing.

To open any tab, including the session's panels, click the toolbar's **+** (on iPhone and iPad, **New Tab** in the title menu), or the **+** at the end of a region's tab bar to open it in that region (`⌘T` does this for the region you are in), or type "open" in the palette and choose **Open…**. Typing a tab or panel name in the palette (such as "diff" or "my issues") finds it too and opens it in its usual place. Open… lists everything the session can open. Its first row is **New Agent**, which [adds another agent](/percolator/docs/guides/sessions-and-worktrees/#several-agents-in-one-session) to the session. The chip in the field says where the tab goes, and its symbol shows that place: **Auto** (its usual place), **Main**, **Side** or **Bottom**. On the Mac, the window behind the palette also marks where the selected row will open. Press `⇥` or tap the chip to switch between **Main**, **Side** and **Bottom**, or press `⌘K` on a row to pick **Open in Main**, **Side** or **Bottom** for that one. A panel may ask for some inputs first, with their values filled in.

## Next steps

- [Sessions and worktrees](/percolator/docs/guides/sessions-and-worktrees/): how checkouts are made, reused and cleaned up.
- [Agents](/percolator/docs/guides/agents/): models, permissions, the composer and trust.
- [Browser and simulator](/percolator/docs/guides/browser-and-simulator/): tabs the agent and you both drive.
- [iPhone](/percolator/docs/guides/iphone/): follow your sessions from your phone.
- [Troubleshooting](/percolator/docs/reference/troubleshooting/)
