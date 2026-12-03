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
4. Platforms (`release-notes/platforms` lists them; pass `--platform` only to narrow): diff touches only `apps/mac/` (or `helpers/`) → `mac`; only `apps/ios/` → `ios`; daemon (`packages/PercolatorCore`, `PercolatorSlots`), protocol, client, UI packages, or both apps → omit the flag (every platform). `scripts/release-notes/check.sh` enforces at least the platforms its header maps (/ptr:done, CI).
5. Text: one plain sentence for the person using the app (what they can now do or what no longer goes wrong, not how), past tense, under 100 characters, led by the feature's name when it has one ("Browser tabs: …"), no type/ref (the script adds them). One note per feature: its sub-issues and follow-up fixes merge into it (step 6) before a release, never a note each.
6. Merge, don't duplicate: scan `release-notes/next/*.txt`. Same kind of fix → edit that line to the combined behaviour and append the ref (`(#1, #2)`). A `FIXED` for a feature whose `NEW` is still pending (not in any compiled `release-notes/<platform>/*.md`) → fold into the `NEW` text.
7. Create, then print the file path and content:

```bash
scripts/release-notes/create.sh <TYPE> [--platform mac] "<note>" <ref>
```
