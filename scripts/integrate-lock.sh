#!/usr/bin/env bash
# A stub (#1594): /ptr:done has no lock anymore. A session that began with the old one meets this after its rebase; `release`
# still frees a lock it holds. Delete once no session from before #1594 is left.
held="$(git rev-parse --git-path ptr-integrate)/held"
if [[ -e "$held" ]]; then rm -f "$held"; echo "integrate-lock: freed the lock this worktree held"; fi
echo "integrate-lock: the lock is gone and no step needs it. Your commits are fine as they are. Don't stop: read
.claude/commands/ptr/done.md again and go on from its step 3 (scripts/queue-verify.sh, then merge_queue_submit)."
[[ "${1:-}" == release ]]
