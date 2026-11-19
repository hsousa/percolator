# Session naming internals (#209, #218, #303, #582, #612)

How auto-naming, issue references, branch fallback and re-title work. Invariants: `packages/PercolatorCore/Sources/PercolatorCore/Sessions/AGENTS.md`.

## Generators

- `NameGenerating` (Daemon: `NameGeneratorRouter`); token `apple` (case-insens.) -> `OnDeviceNameGenerator` (FoundationModels, no account, ignores provider), everything else -> `ProviderNameGenerator`. `cheapest` -> `provider.namingModel(catalog:)`; other entries are literal model ids. First non-nil wins; all nil -> branch fallback, else placeholder stays. Any failure silent. Limited agent: only `apple` entries.
- Claude one-shot (#218): `--tools ""` drops only built-ins; `--strict-mcp-config` required (claude.ai connectors add ~45k tokens); `--bare` unusable (no OAuth/keychain); cwd = daemon home (no repo hooks); 30 s, no retry.
- On-device: `NamingPrompt.onDeviceInstructions` examples required (else branch came out `main-feature`).

## References (#612)

- Unset `sessions.autoName.references` -> `ResolvedAutoName.builtInReferences` (`/cmd <n>`, `/cmd #<n>`, `#<n>`; label `#{id}`) via `matchReferences`; `[]` turns it off. `references` = configured list (Settings shows it).
- A configured `resolve` wins. Only a match on `builtInReference` whose prompt says nothing else (remainder bare: `/ptr:issue 596`, `#596`; a prompt with words never looks up an incidental `#2`) runs `ReferenceResolving.resolveIssue`: `gh issue view N --json title,body` in the workspace, 5 s, gh's own remote check; title + body <=1200 chars -> `NamingPrompt.issueTask`, body fenced as reference data, fence markers defused by `NamingPrompt.fenced`.
- Resolved = not thin: named at create, no marker. Unresolved -> thin path (placeholder `Issue #N`).

## Branch fallback (no model)

- `branchFallbackTitle` from worktree HEAD (stored branch if unreadable): last path component, leading `596-` or issue word + number (`fix-123-`) -> `#N`, other `eng-89-` -> `ENG-89`, leading date dropped, <=3 words.
- Nil for root, `main|master|develop|dev|trunk`, the daemon's placeholder branch (`isPlaceholderBranch`: exactly `branchPrefix` + prompt slug, optional `-N`) or a title equal (any case) to the name.
- Applied title-only when create-time naming lands no name and arms no marker (`applyGeneratedName` gate), and after the last re-title attempt fails (`applyRetitle` gate).

## Re-title (#303, `SessionManager+Retitle`)

- `Session.retitle{turnsLeft, renameBranch, prompt}` armed by `SessionNamer.name()` only while `namePending` for a thin prompt (nothing to name from after removing reference + leading `/command`, or bare `/cmd <token with digit>`; `NameNormalizer.isBareReference`). Armed -> no create-time generation, placeholder stays (#582: generic "Unspecified" names).
- Trigger: `turnSettled` on success only (replies never re-title; a turn's first reply is a workflow step) -> `SessionNaming.retitle` (spends a turn via `beginRetitleAttempt`, title + branch, `applyRetitle` clears the marker; branch follows HEAD if the agent switched it).
- Input: `SessionNamer.retitleTask` = rules, previous title, then `RetitleContext` (person's first message, later ones newest first, agent text newest first as weak evidence; no reasoning/tools/subagents/harness lines; head+tail cut 1200 per message, person <=5000 so agent text fits, 8000 total) fenced as data. `hasAgentText` false (agent wrote nothing) -> attempt not spent.
- Answer checks (`generate(accept:)`, next model on refusal): `retitleTitle` <=40 chars; `isAcceptableRetitle` refuses echo words (session, title, previous, complete…) and workflow words (board, status, PR, CI, commit, monitor…) the person never used, the previous title again (label stripped, any case) and any reference id.
- `turnSettled` also hands a turn to the namer while `namePending` (marker may be armed after an issue lookup); the namer queues it behind the naming. Slot busy -> remembered, run when the slot frees.
- Cleared by request-origin rename and archive. `namePending` untouched (no flicker). Limited agent -> `apple` only.
