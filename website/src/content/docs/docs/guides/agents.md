---
title: Agents
description: Choose a provider, model and permissions, use the composer and transcript, and decide what to trust.
sidebar:
  order: 2
covers:
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/AgentSettings.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Agents/Providers/Claude/ClaudeProvider.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Agents/Providers/Codex/CodexProvider.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Config/ClaudeProjectFiles.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Agent/SettingsMenu.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Agent/SlashPopoverRules.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Agent/TurnFold.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Agent/TurnGallery.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Trust/TrustReviewText.swift
  - apps/mac/Sources/Settings/AgentsPane.swift
  - apps/mac/Sources/Settings/AccountsPane.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Accounts/AccountRow.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Accounts/ConversationHomeMove.swift
  - apps/mac/Sources/Shell/CompactionSection.swift
  - apps/mac/Sources/Shell/PlanApprovalSection.swift
---

Every session has one or more agents. Percolator runs the agent's own command-line tool and shows its work in a transcript you can read, search and answer.

## Providers

Percolator supports Claude Code and Codex. You need the tool installed on your Mac. Percolator finds `claude` and `codex` on your login shell's `PATH`. If it cannot, open Settings › Agents and choose Check Again, or enter the full path there.

You pick the provider when you create a session, at the top of the settings chip's menu or with Provider… in the `⌘K` palette. You can have several accounts per provider. Settings › Accounts lists them. Project Settings… has Provider & Account for the project's default, and a session can use a different one. An account that needs signing in again is marked "Needs sign-in again".

Every account, the System one included, signs in inside Percolator and keeps its own sessions. They do not show up in the Claude or ChatGPT desktop apps or in `claude --resume` and `codex resume` in a terminal. Settings, instructions, skills and plugins still come from `~/.claude` and `~/.codex`. The first time, choose Sign In on the System row in Settings › Accounts. Until then, a System session's prompt fails and asks you to sign in. When you update, Percolator moves the conversations of your existing sessions out of `~/.claude` and `~/.codex` once, so they carry on where they were.

If Claude Code starts in its bare mode, the conversation shows an error. Bare mode ignores your subscription login, hooks and `CLAUDE.md`, and signing in again does not help. You do not see the error if you set `CLAUDE_CODE_SIMPLE` yourself. If an agent starts but prints nothing for two minutes, Percolator ends it and the turn fails. Send the message again to restart it.

## Model, effort and permissions

One chip under the message box shows the model, and any effort or mode that is not the default. Click it to open a menu with three submenus.

- **Model.** The model the agent uses. Other models lists the rest.
- **Effort.** How much the model reasons before it answers.
- **Permissions.** What the agent may do without asking.

Claude Code offers these modes: Manual, Accept edits, Plan, Auto, Bypass permissions and Don't ask. Codex offers Read only, Auto and Full access. Bypass permissions and Full access let the agent run anything without asking, so use them with care.

A new session starts from a default for each of the three. Set the defaults for a project in Project Settings…, or for every project in Settings › Agents.

You can change them in a running session in three ways:

- The settings chip.
- `⌘K`, then Change Model…, Change Effort… or Change Permission Mode….
- A slash command: `/model`, `/effort` or `/permissions`.

### Plan mode and approvals

In Plan mode Claude Code is read-only. In other modes, the agent asks in the transcript when it wants to run something your mode does not allow. Choose Allow or Deny on the card. Questions from the agent appear there too, and you answer them in place. When it asks several at once, they share one card with a tab each, and your answers go out together when you choose **Submit** on the last one. Questions that arrive while you are answering join the same card. **Skip** passes over only the question you are on.

### Approving sessions and agents an agent plans

Agents can plan new sessions of their own, or more agents in their own session. A card in the transcript asks before they start and lists each one. Each project decides whether this needs your approval. See [Sessions and worktrees](/percolator/docs/guides/sessions-and-worktrees/#child-sessions).

## The composer

The message box at the bottom of the agent tab is the composer.

- **Send.** Return sends. Shift-Return adds a line. Typed Markdown is styled as you write, and the message keeps that formatting once sent. Slash commands the agent knows are tinted.
- **Send while it works.** A message you send while the agent is working goes into the current turn, without interrupting it. It shows "Delivered" until the agent reads it. Claude can answer it at once with a quick reply, which appears under your message. To take the message back, point at it and choose Edit or Cancel before the agent reads it (touch and hold it on iPhone and iPad).
- **Queue.** To send a message after the turn instead, press Option-Return. You can also right-click Send and choose "Send after this turn" (touch and hold Send on iPhone and iPad). Slash commands always wait for the turn to end, and so does every message if the agent's version cannot take messages while it works. On a waiting message, Send now sends it into the turn, and Interrupt and send stops the turn first. If the agent cannot take messages, Send now interrupts.
- **Interrupt.** Press Esc to stop the current turn.
- **History.** Press the up arrow in an empty box, or on the first line, to go back through the prompts you sent this agent. In an empty box, a prompt still waiting in the queue comes first, ready to edit. The down arrow goes forward again, back to what you were writing.
- **Slash commands.** Type `/` for the commands Claude Code lists. Codex lists none. Percolator adds `/archive`, `/clear`, `/diff`, `/effort`, `/fork`, `/model`, `/permissions` and `/rename`. Picking one completes it, and Return sends it.
- **Attachments.** Drop images or files on the composer, or paste them. Folders cannot be attached. Settings › General has Send images at, which sets the size images are sent at. A tile's menu can change one image's size.

## The transcript

The transcript shows the conversation: your messages, the agent's replies and what it ran. Under each message, one line sums up the work that answered it ("Worked for 4m 12s", with its steps, the lines it changed and any failure it never fixed), and the agent's answer follows it. Click the line to see every step in order; hover it to see when the turn finished and what it cost. While the agent works, the line says "Working" with the time the turn has taken so far, the latest reply stays in view, and a live line at the bottom names the command running, how long it has run, and what the agent is thinking. When a background task finishes after the agent answered and it picks up again on its own, its new reply appears below, and the answer you were reading stays in view above it. If it ran anything, that turn gets its own line, with a bell and its own time ("Working", then "Worked for 4s"); hover it to see that a background task started it.

- A long conversation opens on its newest messages, enough to fill the window. Older ones load as you scroll up, keeping your place. The output of older steps loads when you open them. If it opens in the middle of a long turn, that turn's line counts the steps loaded so far ("180+ steps"). If they can't load, Load earlier at the top tries again.
- Search it with Search Transcript… (`⌘F`), or search every transcript from the palette.
- Edits show as inline diffs.
- Images the agent generates show under its reply. With several, click a thumbnail to see it large. Click the large image to open it full size, where the left and right arrow keys step through the rest.
- A reply that finished has Fork from Here. See [Sessions and worktrees](/percolator/docs/guides/sessions-and-worktrees/#fork-a-session).
- Show Tasks lists an agent's background tasks and subagents.

## The diff

Show Diff (`⌘D`) or `/diff` opens the Diff tab in the side region. It lists every file the session changed, compared to where the session started. In a worktree that is the branch point. In the project folder it is where the session began. The diff is read-only and updates as files change.

## Compaction

A long conversation fills the model's context. Percolator compacts it for you: the agent summarises older turns and carries on.

Project Settings… has a Context section:

- **Compact After.** Compacts when a turn ends with this much context in use. Off never compacts automatically.
- **Compact When Idle.** Compacts an idle conversation just before its prompt cache expires.

You can also compact right now with Compact Conversation in the `⌘K` palette. Clear Conversation and New Chat are there too.

When an agent hits a usage limit with a known reset time, turn on Continue After Limit Resets under Usage Limits to have it told to continue a minute after the reset.

## Trust for project files

A repository can ask Percolator and your agent to run things on their own. Percolator ignores these until you approve them.

- **Commands in `.percolator.json`**, such as a worktree setup or teardown command.
- **Claude Code files in the repo**: `.claude/settings.json` and `.mcp.json`. Until you approve these, Claude Code runs without the project's settings, `CLAUDE.md` and slash commands.

When something needs review, a notice appears above the session. Choose Review…, read what the repo asks for, then choose Trust These Commands, Trust These Files or Trust Repo. Choose Not Now to leave it ignored.

If a file changes after you approved it, Percolator asks again. You can revoke trust at any time: choose Revoke under Commands in Project Settings…, or Revoke Trust in the project's menu in the sidebar.

An agent may change a project's settings for you. A command it sets never runs until you trust it, and the permission mode always stays yours.

## Percolator's own tools for agents

Every agent session gets a `percolator` MCP server. Through it an agent can open tabs and terminals, drive the browser and simulator, start and message other sessions, add agents to its own, and report back when it is done. See [Agent tools](/percolator/docs/reference/agent-tools/) for the full list.
