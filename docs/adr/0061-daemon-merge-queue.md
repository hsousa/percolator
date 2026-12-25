# 0061. The daemon lands branches through a merge queue per project

- Status: Accepted; amended by 0063, 0064, 0065
- Issue: #1588

## Context

`/ptr:done` rebases, verifies and pushes while the agent holds a machine-wide lock. In 1.5 days sessions spent about 30 h holding or waiting for it, and 10 of 42 holds hit its 60 min cap. The lock knows who holds it, not which commit is landing or what was tested. Other projects have no serialization at all. An agent that submits makes the daemon run a command and push outside that agent's sandbox and permission mode (ADR 0007). A rebase changes commit ids, while archive and `session_report` decide "landed" by ancestry.

mergetrain and Gas Town's Refinery solve the same problem. mergetrain's unattended mode verifies in a fresh worktree each time (cold builds); the Refinery is an AI agent, whose stalls and stuck claims a deterministic queue avoids.

## Decision

The daemon owns one stored queue per git project with a remote. An agent submits its session's `HEAD` from a clean checkout with a tool, and its session is free. One entry at a time, the daemon rebases the pinned commits onto the remote default branch in the queue's own lasting worktree, runs the project's one verify command, and pushes a fast-forward (never forced). Commits land as submitted, never squashed.

- **Consent:** once per project. The first submission waits on a person-only card showing the target branch and the verify command the agent proposes (editable, or land without checks). The answer is stored in the person's settings for the project, outside the repo; a different proposed command asks again. `mergeQueue.verify` and `mergeQueue.landed` may also come from config, as trusted-only keys read from the main checkout, never from the submitted branch.
- **Verify contract:** env `PERCOLATOR_QUEUE_BASE`, `PERCOLATOR_QUEUE_HEAD`, `PERCOLATOR_QUEUE_VERIFIED_BASE`; exit 0 lands, 75 = could not run (retried with growing gaps, then the queue pauses), anything else fails. Lanes, resume and flake reruns are the command's job. It is skipped when the rebase changes nothing and the submitter says it verified that exact commit. No total time cap: it ends after 30 min with no output and no build job queued or running; sleep doesn't count.
- **Failure:** a conflict, failure or stall leaves the queue and starts a turn in the submitting session. A resubmission replaces the entry and goes next, at most 3 times in a row, then to the back. When entries of two different sessions fail in a row, the queue verifies the target branch alone and pauses if that fails.
- **Push:** the intent is stored before the push. After a restart the daemon waits for a surviving `git push` to end, then reads the remote: commit there = landed, else rebase and verify again. Removal and changed settings are checked just before the push and have no effect after it starts. Rejected because the branch moved: rebase and verify again, 3 pushes at most. Then, or on a login or network failure, the queue pauses and notifies.
- **Landing:** the daemon moves the session's checkout to the landed commit when it is clean and still at the submitted one, sets the outcome given at submission (`done`, or `handoff` with its step), tells a parent session, and runs the optional `landed` command (for example, closing issues).
- **Archive** of a queued session is refused; the person may choose Archive When Landed for that session, skipped with a notice when the outcome is a handoff, the checkout has new work, something still runs, or `landed` failed.

Rejected: a queue built from repo scripts (no UI, wake-up or restart handling); lanes in config (path rules move into the daemon); the session's own worktree (blocks it) or a pool slot (cold builds); a card per submission; a fixer agent (no context); a total time cap (fails healthy branches on a busy Mac); batches for now (usually one waiter; wait and verify times are recorded to revisit); intercepting `git push` in a shim (it would return before the work landed); local-only repositories, other target branches and pull requests in the first version; adopting mergetrain.

## Consequences

- Any project with a remote can use the queue without a repo change. A project whose own instructions tell agents to push must point them at the tool.
- The branch's own scripts run unsandboxed as the person. Accepted: the person approved that for the project, as with worktree setup (ADR 0047).
- The queue serializes only what is submitted. Direct pushes and another host's queue still race; the rejected-push path covers them.
- The queue's worktree gets the project's worktree setup, xcslot shims and git hooks, never goes to a session or counts towards the pool, and is removed after a week idle. For Percolator it can hold 35-40 GB.
- Builds don't get faster: the queue frees sessions, not build slots.
- Submitting from the main checkout while it is on the target branch is refused: the daemon never moves that checkout.
