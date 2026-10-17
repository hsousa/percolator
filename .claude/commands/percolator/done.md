---
description: Finish a branch: verify, squash per issue, rebase on main, then ask before pushing and before closing issues.
---

# Done

1. Require a clean tree (offer `/percolator:commit`). Refuse on `main`.
2. Issue numbers come from the branch and the `(#N)` in commit subjects. If there are none, propose `/percolator:create-issue` and ask before rewriting subjects.
3. Verify: `scripts/test.sh 2>&1 | xcsift -f toon -E` and `scripts/build.sh 2>&1 | xcsift -f toon -E`; add `scripts/test.sh --mac` if the app changed. Run `--ui` only as the AGENTS.md run policy allows (scoped, once, announced).
4. Squash to one commit per issue, then `git fetch` and rebase onto `origin/main`. Stop on conflicts.
5. **Ask before integrating.** Options: push the branch and `gh pr create`, or (only with explicit approval) fast-forward `main` and push it. Never push to `main` unasked; never auto-push.
6. **Ask before closing issues.** After merge, `gh issue close <n>` without a comment (no other GitHub comments without approval). Report, don't act on, epics whose children are all closed.
7. Delete the merged branch/worktree you created.
