---
argument-hint: "[title or description of the issue]"
description: Create a GitHub issue in hsousa/percolator with type, priority, status, milestone, parent, and dependencies.
---

# Create GitHub Issue

The issue description is: $ARGUMENTS

If no description was provided, ask what the issue is about.

## 1. Gather details

Infer from the description (ask only if a required field can't be inferred). Ids: `docs/internals/github.md`.

- **Title** — concise, imperative ("Add terminal resize RPC", "Fix socket left behind on crash").
- **Body** — context, acceptance criteria, references (ADR paths, related issues).
- **Type** (required) — `Feature` (new behaviour; also a parent to break into sub-issues), `Bug`, or `Task` (infra/tooling/cleanup).
- **Priority** (required) — Priority field: `Urgent`, `High`, `Medium`, `Low`.
- **Status** (required) — `Todo` (scoped, ready to work on) or `Backlog` (needs scoping, design or breakdown first).
- **`agent` label** (always): every issue this command files is opened by an agent (CONTRIBUTING.md).
- **Area labels** (optional, any) — `area:protocol`, `area:daemon`, `area:client`, `area:mac`, `area:ios`, `area:agent`, `area:terminal`.
- **Milestone** — `v1` if it belongs to the v1 scope (the `v1` milestone's open issues and their parents define it); otherwise none.
- **Parent** (optional) — an open Feature with sub-issues.
- **Blocked by** (optional) — issue numbers.

## 2. Create

```bash
gh issue create -R hsousa/percolator \
  --title "<TITLE>" \
  --body "$(cat <<'EOF'
<BODY>
EOF
)" \
  --type <TYPE> --label agent [--label "area:<x>"] [--milestone v1] [--parent <PARENT>] [--blocked-by <N>,<M>]
```

## 3. Priority and status

```bash
ISSUE_ID=$(gh issue view <NEW> -R hsousa/percolator --json id -q .id)
gh api graphql -f query='mutation($id: ID!, $prio: ID!, $status: ID!) {
  setIssueFieldValue(input: {issueId: $id, issueFields: [{fieldId: "IFSS_kgDOAwiokA", singleSelectOptionId: $prio}]}) { clientMutationId }
  setIssueStatus(input: {issueId: $id, statusId: $status}) { clientMutationId } }' \
  -f id="$ISSUE_ID" -f prio=<PRIORITY_OPTION_ID> -f status=<STATUS_ID>
```

## 4. Report

```
Created #<NUMBER>: <TITLE>
  Type/priority: <type>, <priority>
  Status:        <Todo or Backlog>
  Areas:         <areas or "—">
  Milestone:     <v1 or "—">
  Parent:        #<parent or "—">
  Blocked by:    #<deps or "—">
```
