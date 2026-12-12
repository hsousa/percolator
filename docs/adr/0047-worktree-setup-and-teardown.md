# 0047. Worktree setup and teardown

- Status: Accepted
- Issue: #21

## Context

A new worktree session starts with a tree that often doesn't build: gitignored files (`.env`, local config) are missing, dependencies aren't installed, heavy folders (`node_modules`) are absent. Projects want to declare how to prepare a worktree and how to clean up after one. The config layers include the repo's own `.percolator.json`, which anyone who can push to the repo (or an agent editing it) controls; ADR 0007 gates commands from repo layers behind the person's approval of the config hash. Worktree pool slots (ADR 0015) are recycled, so "a new worktree" includes a reused slot.

## Decision

Config keys `worktrees.setup {copy, link, command, wait}` and `worktrees.teardown {command}`, on every layer.

- `copy`: gitignored files matching relative globs are cloned (copy-on-write) from the project root into the worktree; existing files are kept. `link`: listed relative paths are symlinked to the project root's copy. Both apply on every layer without approval, but only to relative paths inside the project root: no `..` component, no absolute path, and a symlink is never followed out of the root (same reasoning as `worktrees.reuse.wipe`).
- `command` and `teardown.command` are trusted-only keys (ADR 0007 gate). An untrusted or changed config skips them with a notice; the session is never blocked.
- After the checkout (new worktree or recycled slot, for person- and agent-created sessions alike; a fork into a new worktree and an unarchive checked out into a released slot too) the daemon applies copy, then link, then runs `command` in a session terminal titled Setup, cwd = the worktree, env `PERCOLATOR_ROOT_PATH`, `PERCOLATOR_WORKTREE_PATH`, `PERCOLATOR_BRANCH`, `PERCOLATOR_SESSION_ID`. Daemon notices (skipped command, copy/link errors) print into that terminal, control characters replaced. Exit 0 with no notice closes the tab; a failure or a notice keeps it open.
- `wait: false` (default): the first prompt is sent at once. `wait: true`: the session is idle with the Setup terminal running and the first prompt is held until the command exits 0; on failure it is never sent (the Setup terminal stays open). The hold is in memory: a daemon restart during setup drops the prompt. Not `.creating`: startup `reconcile` removes `.creating` rows, and a spawn would block for the whole setup.
- `session.runSetup` (person only, Session menu and palette) re-runs setup (copy, link, command) in a fresh Setup terminal; while a Setup terminal still runs its command it shows that one instead. A held first prompt is not sent by it.
- On archive (and project removal), before the worktree is removed or its slot released, `teardown.command` runs hidden in the worktree with the same env and a 120 s timeout; failure is logged and never blocks the archive.

Rejected: cloning every gitignored file (drags in build output); gating `copy`/`link` (a fresh clone gets no `.env` until approval, while confinement already removes the risk); blocking create on an untrusted config (agent-spawned children would fail); a `Session` setup-status field (protocol bump; the terminal already shows it on every host); a per-session "skip setup" option (stopping the terminal suffices).

## Consequences

- Clients learn setup state only from the Setup terminal; no wire field describes it.
- Repo config can make the daemon read and link files only inside the project root; any command still needs approval.
- A setup that edits a linked folder edits it for every worktree sharing it.
- Teardown failures are invisible apart from the log; a project needing guaranteed cleanup can't rely on it.
