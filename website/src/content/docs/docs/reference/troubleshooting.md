---
title: Troubleshooting
description: Fixes for the problems you are most likely to hit, and where to get help.
sidebar:
  order: 3
covers:
  - packages/PercolatorCore/Sources/PercolatorCore/Server/LinkTrace.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserHostTransport.swift
  - packages/PercolatorClient/Sources/PercolatorClient/ProviderAvailability.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Trust/TrustReviewText.swift
  - apps/mac/Sources/Shell/ConnectionBannerModel.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Hosts/DatabaseProblemPresentation.swift
---

Fixes for the problems people run into most, by symptom. If yours isn't here, see [Get help](#get-help).

## The daemon is not running, or keeps reconnecting

Percolator's work happens in a background service, the daemon. The app is a window onto it. A notice above the session tells you when the app cannot reach it. While it shows, other notices about that Mac stay hidden. When there is more than one notice, choose **N more** to see the rest.

- **Reconnecting to the daemon…** Wait a few seconds. The app retries on its own.
- **Restarting the daemon: it is a different version.** The app is replacing an old daemon after an update. It finishes by itself. If sessions are still running, the notice can offer **Restart Now**.
- **The daemon is stopped.** You stopped it with **Quit Daemon…** in the menu bar item. Choose **Start Daemon** in the notice, or open Percolator again.
- **Allow Percolator's background service in System Settings → Login Items.** macOS is holding the service back. Turn Percolator on in Login Items.
- **Can't connect to the daemon:** followed by a reason. The reason says what to change. For example, a very long home folder path can stop the connection.

If the notice stays, quit Percolator from its menu and open it again. Then look at the logs.

## My projects are missing

If Percolator cannot load your projects, the sidebar says why instead of showing an empty list. Your project folders are never touched.

- **Couldn't Load Projects.** The database could not be opened. Your projects are still in it, but nothing you change now is saved. Restart the daemon from the menu bar item. If it happens again, look at the [logs](#find-the-logs).
- **Update Percolator to See Projects.** A newer version of Percolator saved them. Update Percolator on that Mac.
- **Projects Were Lost.** The database was damaged and there was no usable backup. The message says where the damaged file is kept. Add your project folders again.
- **Couldn't Read Projects.** The projects are saved, but this version cannot read them. Update Percolator, or [get help](#get-help).

## Find the logs

The daemon writes to the macOS unified log under the subsystem `dev.percolator.daemon`. Read it in Terminal:

```sh
log show --info --last 2h --style compact --predicate 'subsystem == "dev.percolator.daemon"'
```

Narrow it to one area with a category, for example `links` (connections between the app and the daemon), `projects`, `remote` or `devices`:

```sh
log show --info --last 2h --predicate 'subsystem == "dev.percolator.daemon" AND category == "links"'
```

Add `--start '2026-12-04 00:40'` to look from a given time. These logs hold no prompts, transcripts, tokens, or project names and paths.

The built-in browser keeps its own log at `~/.percolator/logs/browser-host.log`.

## A project's settings are not applied

A project's `.percolator.json` can hold commands, and `.percolator.local.json` too. Percolator holds those back until you approve them. Settings that run nothing still apply.

If a setting such as a setup command, a terminal command or the permission mode does nothing:

1. Open the project and look for its trust prompt, such as **Run this repo's commands?** It lists exactly what the file would run.
2. Review the list and choose **Trust These Commands**. A project's Claude settings and MCP files are approved the same way, with **Trust These Files**, or both at once with **Trust Repo**.
3. If you approved before, the file may have changed since. Percolator ignores the changed commands and asks again.

Settings keys that need trust are listed in the [settings reference](/percolator/docs/reference/settings/#trust).

If a file has a typo or a wrong type, Percolator skips the broken part and keeps the rest. Check the key names against the [settings reference](/percolator/docs/reference/settings/).

## Percolator can't find my agent

Percolator looks for `claude` and `codex` on your login shell's `PATH`. It tells you in Settings > Agents when it cannot find one: it was not found on `PATH`, or not found at its configured binary path.

1. Check that `claude` or `codex` runs in Terminal.
2. Open Settings > Agents and choose **Check Again**.
3. If the program lives somewhere else, enter its full path there. In the config file, that is `claude.binaryPath` or `codex.binaryPath` in `~/.percolator/config.json`. The path must be absolute or start with `~`.

If it says your login shell could not be read, or took too long to start, your shell startup files are probably slow or waiting for input. Fix that, then choose **Check Again**. Setting the binary path avoids the lookup.

## A video or its sound doesn't play in a browser tab

The built-in browser can't play H.264 or HEVC video, AAC sound or HLS streams. An MP4 file may not start, a streaming site may say that your browser isn't supported, or a video may play without sound. The page itself is probably fine.

Open the page in Safari or in a simulator instead. If it is your own page, offer AV1 or VP9 video with Opus sound. See [Video and sound](/percolator/docs/guides/browser-and-simulator/#video-and-sound).

## Low on disk

Worktrees, build products and simulators take space. When free space drops below a limit, Percolator shows a Low disk space notice and starts to free what it can, such as worktrees nobody is using and ignored files. It never deletes files git tracks. It counts the space that is free right now, so Finder, which adds what macOS could clear, may show more.

When a session has been idle for a day, Percolator deletes the Swift and Xcode build output of its worktree, or after an hour when space is low. Your code, your changes and the chat stay, and the next build there takes longer. Change the wait with `disk.idleBuildHours`. A second build kept inside a `.build` folder, such as one for code coverage, goes after 12 hours without use.

All worktrees together may use one eighth of the disk for build output, or 50 GB if that is more. Past that, Percolator deletes the builds unused the longest, and keeps the ones you are working with. Change the limit with `disk.buildLimit`.

Percolator also deletes what Xcode's test runs leave behind: system log archives after a day, and build folders that hold only logs and test results after three days.

To free space yourself, open a project's disk usage (**Show Disk Usage**) to see what each checkout uses, then choose **Reclaim…**. You can also set when Percolator steps in with `disk.lowSpace`, and tell it which ignored files it may delete with `disk.disposable`. See the [disk section of the settings reference](/percolator/docs/reference/settings/#disk).

## A build is stuck in the queue

Percolator runs builds and tests from all agents through one [build queue](/percolator/docs/guides/build-queue/), so a build may wait for others to finish.

1. Click the build queue card at the bottom of the sidebar to see what is ahead of it.
2. Stop a job you do not need, or choose **Run next** on yours.
3. In Settings > Build queue, raise the limits if your Mac has room.
4. In a terminal Percolator started, `xcslot status` shows the same picture.

If a command ends with exit code `75`, it gave up waiting. If it ends with `124`, the queue stopped a hung run and printed the path of a hang report. See [exit codes](/percolator/docs/guides/build-queue/#exit-codes-you-may-see).

If you want a command to skip the queue once, run it with `XCSLOT_DISABLE=1` set.

## Pairing and connecting

For your iPhone or another Mac to reach this Mac:

1. On the Mac, open Settings > Remote and check that **Remote access** is on.
2. Check that the network you use is switched on there. For Tailscale, turn on your Tailscale network under **Network**, and make sure Tailscale is connected on both devices.
3. Choose **Pair a Device…** and scan the code in the iPhone app. If pairing fails, choose **New code** and try again.
4. A message that starts "Couldn't reach" and lists the routes it tried means the devices are not on the same network or VPN.

If **New devices can pair** is set to **With an invitation only**, pair with an invitation. A device you revoked in Settings > Remote has to pair again.

More in [iPhone](/percolator/docs/guides/iphone/) and [Remote Macs](/percolator/docs/guides/remote-macs/). For notifications that do not arrive, see [Notifications](/percolator/docs/guides/notifications/).

## Get help

- The [support page](/percolator/support/) has the contact address and the answers to common questions.
- Report a bug or ask for a feature on [GitHub](https://github.com/hsousa/percolator/issues).

When you write, say which Percolator version you run, what you did, what you expected and what happened. Include the relevant lines from the logs. They hold no prompts or project names, but check them before you send them.
