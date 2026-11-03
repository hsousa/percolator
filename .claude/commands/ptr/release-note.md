---
argument-hint: "[issue number]"
description: Create a release-note fragment for the current changes (per platform).
---

# Create Release Note

Input: `$ARGUMENTS` (issue number).

1. Reference: `$ARGUMENTS` if a number; else the leading number of the branch name (`claude/264-x` → `264`); else `git rev-parse --short HEAD`.
2. Understand the change: `git diff main...HEAD`; `gh issue view <n> -R hsousa/percolator --json title,labels`. Parent (feature/scaffolding label?):

```bash
gh api graphql -f query='query($number: Int!) { repository(owner: "hsousa", name: "percolator") { issue(number: $number) { parent { number labels(first: 20) { nodes { name } } } } } }' -F number=<n> | jq -r '.data.repository.issue.parent | select(.) | {number, labels: [.labels.nodes[].name]}'
```

3. Type (first match):
   - Sub-issue of a `feature`/`scaffolding` parent → `INTERNAL` (one `NEW` note tied to the parent is created by hand when the whole feature ships). Exception: a parent that is only a tracking container (audit/sweep, no single shippable outcome) → ordinary rules.
   - Diff only touches non-product files (scripts, docs, `.claude/`, `release-notes/`, tests) or label `chore`/`refactor`/`docs` → `INTERNAL`.
   - Label `bug` → `FIXED`; label `feature` → `NEW`; else ask.
4. Platforms (`release-notes/platforms` lists them; pass `--platform` only to narrow): diff touches only `apps/mac/` → `mac`; only a future iOS app → `ios`; daemon (`packages/PercolatorCore`), protocol, client, UI packages, or both apps → omit the flag (every platform).
5. Text: one plain sentence, past tense, under 100 characters, no type/ref (the script adds them).
6. Merge, don't duplicate: scan `release-notes/next/*.txt`. Same kind of fix → edit that line to the combined behaviour and append the ref (`(#1, #2)`). A `FIXED` for a feature whose `NEW` is still pending (not in any compiled `release-notes/<platform>/*.md`) → fold into the `NEW` text.
7. Create, then print the file path and content:

```bash
scripts/release-notes/create.sh <TYPE> [--platform mac] "<note>" <ref>
```
