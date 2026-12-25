---
title: Percolator docs
description: How to use Percolator, the native Mac app for Claude Code and Codex, and its iPhone companion.
covers: []
---

Percolator is a native Mac app for running coding agents (Claude Code and Codex). Each task gets its own session: a
working folder (your project, or a git worktree of it) with the agent's conversation, terminals, a diff, a browser and
an iOS simulator beside it. The iPhone app follows the same sessions from your pocket.

## How it fits together

- **The Mac app** is the window you work in.
- **A background service** on each Mac runs the agents, terminals and git, so sessions keep going when you close the
  window.
- **The iPhone app**, and other Macs, connect to that service over an encrypted connection once paired.

## What Percolator is not

- **Not an AI service.** Percolator has no model of its own. Agents run with your own Claude Code and Codex sign-ins,
  and what they send goes to those providers.
- **Not a cloud service.** There is no account. Your iPhone and other Macs talk to your Mac directly. Only push
  notifications pass through a relay.
- **Not a replacement for Xcode.** Builds and tests run with the Xcode on your Mac; Percolator queues them so agents
  don't trip over each other.

## Start here

- [Getting started](/percolator/docs/getting-started/): install, add a project, start your first session.

## Guides

- [Sessions and worktrees](/percolator/docs/guides/sessions-and-worktrees/): how work is split into sessions and kept
  apart in worktrees.
- [Agents](/percolator/docs/guides/agents/): choose a provider, model and permission mode; approvals, plans and
  compaction.
- [The iPhone app](/percolator/docs/guides/iphone/): pair your phone and work with sessions from it.
- [Remote Macs](/percolator/docs/guides/remote-macs/): work on one Mac's sessions from another, at home or away.
- [Notifications](/percolator/docs/guides/notifications/): when Percolator tells you an agent needs you, on the Mac
  and the phone.
- [Build queue](/percolator/docs/guides/build-queue/): how parallel Xcode builds and tests take turns.
- [Merge queue](/percolator/docs/guides/merge-queue/): let finished sessions check and land their work, one at a time.
- [Browser and simulator](/percolator/docs/guides/browser-and-simulator/): the tabs you and your agents share.
- [Panels](/percolator/docs/guides/panels/): write your own native tabs as small programs, or have an agent write
  them.

## Reference

- [Settings](/percolator/docs/reference/settings/): every config file and key.
- [Agent tools](/percolator/docs/reference/agent-tools/): the tools Percolator gives agents.
- [Troubleshooting](/percolator/docs/reference/troubleshooting/): fixes by symptom, and where to get help.
