---
argument-hint: "[issue number]"
description: Commit the current changes as one `type: description (#issue)` commit. Never pushes.
---

# Commit

1. In parallel: `git status`, `git diff HEAD`, `git log -5 --oneline`. Nothing to commit: say so and stop.
2. Issue number: `$ARGUMENTS`, else from the branch name (`claude/<n>-...`), else ask.
3. Refuse to stage secrets (`.env`, keys, tokens). Stage files by name, not `git add -A`.
4. If packages changed, run `scripts/test.sh <package> 2>&1 | xcsift -f toon -E` for each touched one; stop on failures. Never run `--ui` here (UI-test run policy: `apps/mac/UITests/AGENTS.md`).
5. One commit: `type: description (#n)` (feat, fix, chore, refactor, test, docs, build), a body that says why, and the attribution line from the harness. Use a HEREDOC.
6. Report the SHA. Do not push.

On `main` or any branch you didn't create, ask before committing.
