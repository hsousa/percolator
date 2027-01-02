---
title: Notifications
description: When Percolator notifies you on the Mac and the iPhone, how it decides you are away, and how to keep a Mac awake for your agents.
sidebar:
  order: 5
covers:
  - apps/mac/Sources/Settings/NotificationsPane.swift
  - apps/mac/Sources/Settings/PushAwaySection.swift
  - apps/mac/Sources/Settings/KeepAwakeHostSection.swift
  - apps/mac/MenuBar/MenuBarContent.swift
  - apps/ios/Sources/Shell/PushSettingsSection.swift
  - apps/ios/Sources/Shell/NotificationPermissionSection.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Notifications/PushAwayPresentation.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Notifications/PushStatusPresentation.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Hosts/KeepAwakePresentation.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/NotificationText.swift
---

Percolator tells you when an agent needs you or has finished, so you can leave a session running and come back to it. The host decides what is worth a notification. Each device you use shows it.

## What notifies you

- **Needs you.** An agent asks for approval or asks a question.
- **Finished and reports.** A turn ended, or an agent reported done, blocked, failed or a hand-off. If the agent's work is in the [merge queue](/percolator/docs/guides/merge-queue/), this comes once it has landed.
- **Usage limits.** A usage limit was reached, or it reset.
- **Terminal alerts.** A terminal rang its bell or asked for attention.
- **Merge queue.** The [merge queue](/percolator/docs/guides/merge-queue/) asks for your approval, paused because of a problem, or couldn't hand failed work back to its session.

A notification names the host, project and session, and says what happened. An approval shows the tool and what it wants to do.

In a session with several agents, each agent has its own notification, which also names the agent. Clicking or tapping it opens that agent's tab.

Percolator doesn't notify you about an agent whose tab you are looking at. If its tab is behind another one, you still hear from it.

## On the Mac

Notifications use the macOS notification system. Open **Settings**, then **Notifications** to see whether macOS lets Percolator post them. The pane shows one of these states and the button that fixes it:

- **Notifications aren't set up.** Choose **Allow Notifications**.
- **Notifications are off.** Open System Settings to turn them on.
- **Banners are off** or **Notifications arrive quietly.** Open System Settings to change the style.

An approval notification has **Allow**, **Deny** and **Reply** buttons. A question has **Reply**. **Allow** and **Reply** need the Mac unlocked. Click the notification to jump to the session.

## On the iPhone

The iPhone gets two kinds of notification.

- While the app is open, it notifies you about sessions you aren't looking at.
- When it isn't open, the Mac sends a push notification, but only when you are away.

Open the app's settings and go to **Notifications**:

1. Allow notifications when iOS asks, or fix it in iOS Settings.
2. Turn on **Push Notifications**.
3. Under **Notify Me About**, choose which groups you want: **Needs You**, **Finished and Reports**, **Usage Limits** and **Terminal Alerts**.
4. Under **Hosts**, switch a host off to mute it.

Each host has its own status line, such as **Waiting for the host**, and the delivery details: when the last push arrived and whether it failed. A button there sends a test notification.

Pushes are encrypted on your Mac and travel through an end-to-end encrypted relay. The relay can't read them.

### When a push is sent

The Mac sends a push to a phone only if all of these hold:

- Push is on for that phone and the host isn't muted.
- The notification belongs to a group you chose.
- The phone isn't connected with the app in the foreground.
- You are away from every Mac connected to this host.

## Away detection

Percolator treats you as away from a Mac when any of these is true:

- The Mac has had no input for a set time.
- The Mac's notifications are off.
- You used your phone more recently than the Mac. Using the phone counts as away until the Mac sees new input.
- The screen is locked, for approvals and questions only. The push then goes out at once.

Set the thresholds on the host under **Settings**, **Remote**, **Phone Notifications**. The iPhone app shows the same two controls:

- **Push after you're away for** sets the idle time. The picker offers 1, 2, 5, 10, 15, 30 and 60 minutes.
- **Locked screen means away** controls the locked screen rule.

They are the config keys `push.awayAfterMinutes` and `push.lockCountsAsAway`:

```json
{
  "push": {
    "awayAfterMinutes": 5,
    "lockCountsAsAway": true
  }
}
```

`awayAfterMinutes` defaults to 2. In the config file it is a whole number of minutes, limited to 1 through 60. `lockCountsAsAway` defaults to `true`. Both are read from your global config only.

If no Mac is connected to the host, you count as away.

## Keep the Mac awake

A sleeping Mac can't run agents or send pushes. **Stay awake while agents work** stops the host from sleeping while an agent runs a turn, a background task or a build, or while it clones a repository, and for a minute after. An agent waiting for you doesn't count. The display still sleeps, and closing a laptop's lid still puts the Mac to sleep.

It is on by default. Find it under **Settings**, **Host**, **Agents**, **Sleep**. The iPhone shows the same switch on the host's page. In the config file it is `host.keepAwake`.

## The menu bar

Percolator adds an icon to the macOS menu bar, even when the app's window is closed. Its menu lists the sessions under **Waiting for you** and **Running**, the build queue, and a warning when disk space is low. **Open Percolator** brings the app up. **Restart Daemon…** and **Quit Daemon…** control the background process that runs your sessions, and each asks first.

If notifications don't arrive, see [Troubleshooting](/percolator/docs/reference/troubleshooting/).
