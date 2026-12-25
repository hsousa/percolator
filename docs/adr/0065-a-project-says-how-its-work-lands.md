# 0065. A project says how its work lands, and the first landing asks

- Status: Accepted; amends 0061 and 0063
- Issue: #1598

## Context

ADR 0061 tells agents to land through the merge queue unless the project's own instructions say otherwise. A project that uses pull requests, or wants finished work landed unasked, has to say so in `AGENTS.md`: worded differently everywhere, read differently by each agent, and usually committed. The person should choose for themselves in any repository without committing a file, and without having to find a setting first. An agent with git access can always push by itself; only branch protection prevents that. Codex gets no launch hint from Percolator, only tool descriptions.

## Decision

Two landing settings, read as ADR 0063 says (global, the target branch's shared value, the person's local file):

- `landing.method`: `queue`, `pullRequest` or `none` (stop at a finished branch, hand it over). Unset: ask. A project whose queue is already approved counts as `queue` and is not asked.
- `landing.when`: `asked` (default) or `finished` (land once the work is done and checked).

**Asking.** Agents call `merge_queue_submit` before landing in any way, pull requests included. With no method, the submission waits on the consent card, which first asks how; the queue's rows show, and are approved, only with the queue. The answer is stored as the person's own `landing.method`. Not Now stores nothing. With another method the tool refuses and says what to do instead; work held by the card returns to its session with the same words. For Everyone, the asking agent is also told to commit `landing.method` to `.percolator.json` in its checkout, so it reaches the branch with that work.

**Who decides.** What the person directly asks goes before the setting, the setting before the project's instructions. The queue takes nothing while the method is another one. Agents can't change either key with a tool; in the person's untracked local file both are trusted-only keys. A shared `method` applies without approval: it runs nothing, and the queue keeps its consent. A shared `finished` never applies by itself: the person turns it on, which stores it as their own.

**Changing the method** away from the queue returns what waits or is being checked to its sessions, which are told the new way. A started push is settled as always. The queue's approval goes with it, so nothing that makes the setting stop applying later (an edited or untrusted local file) opens the queue unasked.

**Pull requests** are the agent's work with the tools it has. Percolator doesn't create, track or merge them.

Rejected: asking only on a queue submission (never seen by projects that use pull requests) or when a project is added (no context yet); a second card for the queue's approval; the daemon writing the shared file for Everyone (an uncommitted change stops the project folder from following the branch); asking about a shared method; letting queued work finish the old way; a method that pushes directly (agents race).

## Consequences

- `AGENTS.md` no longer needs to say how work lands, and a new way to land is a value of `landing.method`, never an instruction in prose.
- Except for the queue it stays an instruction: Percolator can't hold back a push or a pull request.
- The person's copy stays after Everyone, so a later shared change doesn't reach them until they remove theirs.
- A running agent learns of a change at its next launch, or when the tool refuses.
