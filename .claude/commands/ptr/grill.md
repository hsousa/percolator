---
argument-hint: "[issue number, feature or idea]"
description: Grill the user on a feature, design or plan until every decision is settled, then record the outcome (issue comment, ADR, sub-issues). Use for design-heavy or underspecified work, or when the user says "grill me".
---

# Grill

Subject: $ARGUMENTS (issue number → `gh issue view <n> -R hsousa/percolator --comments` first; empty → ask).

Interview the user until you share one understanding. Model it as a design tree: each decision branches into the decisions that hang off it.

- **Rounds.** The frontier = every open decision whose prerequisites are settled. Ask the whole frontier each round via `AskUserQuestion` (≤4 questions per call: a bigger frontier takes several calls in the same round). Each question: 2-4 concrete options, your recommended one first, labelled `(Recommended)`, with the trade-off in its description. Use `preview` to compare code shapes, wire layouts or UI sketches.
- A question that depends on another question still open belongs to a later round. After each round recompute the frontier: answers settle branches and unblock others.
- **Facts are your job, decisions are the user's.** Never ask what the code, git history, AGENTS.md, ADRs (`docs/adr/`) or `gh` can answer: look it up (inline; an `Explore` subagent, `model: "sonnet"`, only for a broad sweep). Keep asking the rest of the frontier while a lookup runs; only its dependent questions wait. Before ending a turn on questions, TaskStop background lookups you no longer need (a late notification wakes you and buries the questions).
- Cover what Percolator decisions usually hinge on: layer ownership (daemon vs client vs app), wire/persisted shape and compatibility, failure and removal paths, remote vs local host, test strategy, what is out of scope.
- Done when the frontier is empty: every branch visited, nothing silently assumed.

## Record

Show the settled tree (decision → choice → one-line reason, plus rejected options) and ask the user to confirm it. Act only after the confirmation, then:
- Hard-to-reverse architecture decisions (wire format, persisted schema, security model, layering, third-party dependency) → ADR from `docs/adr/template.md`, next number + index line in `docs/adr/README.md`.
- Everything else → a comment on the issue (the confirmation is the approval to post), or the body of a new issue via `/ptr:create-issue`.
- Work too big for one issue → sub-issues via `/ptr:create-issue` (parent = the Feature being broken down, blocked-by order; parent status Backlog → Todo). Stop and hand off the list.
- Called from `/ptr:issue` for a routine issue → return to its design step with the decisions; nothing to file.
