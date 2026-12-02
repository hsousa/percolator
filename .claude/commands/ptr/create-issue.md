---
argument-hint: "[title or description of the issue]"
description: Create a GitHub issue in hsousa/percolator with labels, milestone, parent epic, and dependencies.
---

# Create GitHub Issue

The issue description is: $ARGUMENTS

If no description was provided, ask what the issue is about.

## 1. Gather details

Infer from the description (ask only if a required field can't be inferred):

- **Title** — concise, imperative ("Add terminal resize RPC", "Fix socket left behind on crash").
- **Body** — context, acceptance criteria, references (ADR paths, related issues).
- **Type label** (required) — `feature`, `bug`, `scaffolding` (infra/tooling/cleanup), or `design`.
- **Priority label** (required) — `P1-high`, `P2-medium`, `P3-low`.
- **`agent` label** (always): every issue this command files is opened by an agent (CONTRIBUTING.md).
- **Area labels** (optional, any) — `area:protocol`, `area:daemon`, `area:client`, `area:mac`, `area:ios`, `area:agent`, `area:terminal`.
- **Milestone** — `v1` if it belongs to the v1 scope in `docs/superpowers/specs/2026-10-16-percolator-v1-design.md` (historical spec, still the scope reference); otherwise none.
- **Parent epic** (optional) — open epics: `gh issue list -R hsousa/percolator --label epic`.
- **Blocked by** (optional) — issue numbers.

## 2. Create

```bash
gh issue create -R hsousa/percolator \
  --title "<TITLE>" \
  --body "$(cat <<'EOF'
<BODY>
EOF
)" \
  --label "<TYPE>" --label "<PRIORITY>" --label agent [--label "area:<x>"] [--milestone v1]
```

## 3. Relationships

```bash
# Sub-issue of an epic
PARENT_ID=$(gh issue view <PARENT> -R hsousa/percolator --json id -q .id)
CHILD_ID=$(gh issue view <NEW> -R hsousa/percolator --json id -q .id)
gh api graphql -f query="mutation { addSubIssue(input: {issueId: \"$PARENT_ID\", subIssueId: \"$CHILD_ID\"}) { issue { number } } }"

# Blocked by
ISSUE_ID=$(gh issue view <NEW> -R hsousa/percolator --json id -q .id)
BLOCKING_ID=$(gh issue view <BLOCKER> -R hsousa/percolator --json id -q .id)
gh api graphql -f query="mutation { addBlockedBy(input: {issueId: \"$ISSUE_ID\", blockingIssueId: \"$BLOCKING_ID\"}) { clientMutationId } }"
```

## 4. Report

```
Created #<NUMBER>: <TITLE>
  Type/priority: <type>, <priority>
  Areas:         <areas or "—">
  Milestone:     <v1 or "—">
  Parent:        #<epic or "—">
  Blocked by:    #<deps or "—">
```
