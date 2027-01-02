---
title: The iPhone app
description: Pair an iPhone with your Mac, work with sessions from the phone, and get notified when an agent needs you.
sidebar:
  order: 3
covers:
  - apps/ios/Sources/Pairing/*
  - apps/ios/Sources/Shell/HostSettingsPage.swift
  - apps/ios/Sources/Shell/HostPickerButton.swift
  - apps/ios/Sources/Workspace/AgentTab.swift
  - apps/ios/Sources/Workspace/TerminalTab.swift
  - apps/ios/Sources/Workspace/TabsMenu.swift
  - apps/ios/Sources/Shell/ProjectPageView.swift
---

The iPhone app is a window onto your Macs. Your sessions, agents, terminals and git state stay on the Mac. The phone connects to it, shows what is happening and lets you answer.

It is in public beta on TestFlight and needs iOS 26 or later. [Join the TestFlight beta](https://testflight.apple.com/join/vuqE7yh1), install the app, then pair it with a Mac.

## Before you pair

Pairing needs a Mac that other devices can reach.

1. On the Mac, open **Settings**, then **Remote**.
2. Turn on **Remote access**.
3. Check the networks the Mac may listen on. See [Remote Macs](/percolator/docs/guides/remote-macs/) for the choices.

The phone must be able to reach the Mac over one of those networks. On the same Wi-Fi that works at once. Away from home, put both devices on Tailscale.

## Pair the iPhone

1. On the Mac, in **Settings**, **Remote**, click **Pair a Device…**. A QR code and a link appear. They are valid for 5 minutes and pair one device.
2. On the iPhone, open the app and choose **Pair a Host**. If you already have a host, tap the host button at the top of the sessions list and choose **Pair a Host…**.
3. Scan the QR code with the camera. You can also choose **Paste Link** and paste the link you copied with **Copy link**.
4. Check the host name and the fingerprint, then tap **Pair**.

An invitation needs no approval on the Mac. The app tries the routes listed in the invitation in order and keeps retrying the local and Tailscale ones. If it can't reach the Mac, turn on Tailscale or join the Mac's network, then tap **Try Again**.

The Mac lists the phone under **Devices** in the same pane, with the name the phone chose when it paired. Pairing is explained in [Remote Macs](/percolator/docs/guides/remote-macs/#how-pairing-and-trust-work).

:::note
As the pairing screen says, a release build of the iPhone app pairs only with Percolator, the release Mac app.
:::

If the app has no hosts, **See a Demo** shows the app with sample data. Nothing is stored, and the demo ends when you pair a real host.

## What you can do from the phone

Everything runs on the Mac. The phone is a thin client for it.

- **Browse sessions.** The sidebar lists projects and sessions of the host you are looking at. Sessions that need you show a badge.
- **Create and organize sessions.** Start a new session from the compose button, the command palette or a project's `+`. On a GitHub, GitLab, Forejo, Linear or Jira issue open in a browser tab, the ⋯ menu has [Start Session](/percolator/docs/guides/browser-and-simulator/#start-a-session-from-an-issue), and a GitHub issue's page [shows its session](/percolator/docs/guides/browser-and-simulator/#the-session-in-a-github-issues-page). Rename, fork, stop and archive from a session's long-press menu. Drag to reorder.
- **Switch spaces.** With several [spaces](/percolator/docs/guides/sessions-and-worktrees/#spaces), tap a chip above the list or swipe the list sideways. To add the first one, tap the host button and choose New Space….
- **Read the transcript and write to the agent.** The agent tab has the same transcript as the Mac and a composer to send messages, queue them and interrupt a turn. With [several agents in a session](/percolator/docs/guides/sessions-and-worktrees/#several-agents-in-one-session), tap the tab's title to switch between them, add one, rename it or close it.
- **Open a project's workspace.** Tap a project in the list to open [its workspace](/percolator/docs/guides/sessions-and-worktrees/#the-projects-workspace) on the tab you last used there. Tap the tab's title to switch to another tab, or choose New Tab to add one. The tabs are the same as on the Mac. Overview is always first in the list, and has **Reopen** for the chats you closed and a gear for the project's settings.
- **Set up a project.** Choose **Set Up Project** on a project's Overview to [have an agent suggest its settings](/percolator/docs/guides/sessions-and-worktrees/#set-up-a-project-with-an-agent). If you accept a command, review and trust it on the Mac. Overview also says [when setup breaks or may be out of date](/percolator/docs/guides/sessions-and-worktrees/#when-setup-breaks-or-goes-out-of-date).
- **Answer the agent.** Approval requests and questions appear in the transcript. You can answer them there or from a notification. When an agent [asks for a project](/percolator/docs/getting-started/#when-an-agent-asks-for-a-project), its card appears in the transcript too, but there's no notification.
- **Look at the work.** Open the diff, a browser tab or a simulator tab of the session. The browser and the simulator stream from the Mac, and the video stops shortly after you leave the app. When an agent drives a page, you can [take it over and hand it back](/percolator/docs/guides/browser-and-simulator/#agents-and-the-browser) as on the Mac.
- **Use a terminal.** Terminal tabs run on the Mac and work as they do there. A row above the keyboard has esc, ctrl, alt, tab and the arrow keys. Tap ctrl or alt to use it with the next key, or double-tap to keep it on. Tap a link to open it.
- **Use the command palette.** Open it from the bottom bar to change an agent's model, effort and mode or run other actions.
- **Follow the merge queue.** Allow a project's first landing, see where a session's work is, read the log, and pause, resume or remove work on the project's Overview. Once the work has landed, archive the session from its card. When the project folder is behind, Overview says why and can update it. See [Merge queue](/percolator/docs/guides/merge-queue/).
- **Watch the build queue.** The bottom bar opens the queue of builds and simulators on the host.
- **Change settings.** A host's settings and each project's settings hold what the Mac exposes for them, such as whether [hidden browser tabs sleep](/percolator/docs/guides/browser-and-simulator/#sleeping-tabs).

Some Mac features are not on the phone. The merge queue's commands are set on the Mac. There is no file browser, and a tab menu picks what shows instead of regions with tab bars.

## Switch between Macs

The phone shows one host at a time. Tap the host button at the top of the sessions list to switch between hosts, pair another one with **Pair a Host…**, or open **Manage Hosts…**.

## Notifications

The phone notifies you while the app is open for sessions you aren't looking at. For the rest, the Mac sends push notifications when you are away. Set both up in the app's settings, under **Notifications**. See [Notifications](/percolator/docs/guides/notifications/) for when they fire and how to tune them.

## Keep the Mac reachable

The host must be awake to answer. In **Settings**, **Host**, **Agents** on the Mac, **Stay awake while agents work** keeps it awake while an agent runs. Open the host's page on the phone to see the same switch. See [Notifications](/percolator/docs/guides/notifications/#keep-the-mac-awake).

## Unpair

On the phone, open the host list, choose **Manage Hosts…**, open the host and tap **Unpair** followed by the host name. The phone stops connecting to that host, and the host's sessions and notifications leave the phone. To pair again you need a new invitation.

To end access from the Mac instead, choose **Revoke…** next to the device in **Settings**, **Remote**, **Devices**. The device loses access immediately and has to pair again.
