# Session naming internals (#209, #218, #303, #582, #612, #1627)

How auto-naming, issue references, branch fallback and re-title work. Invariants: `packages/PercolatorCore/Sources/PercolatorCore/Sessions/AGENTS.md`.

## Generators

- `NameGenerating` (Daemon: `NameGeneratorRouter`); token `apple` (case-insens.) -> `OnDeviceNameGenerator` (FoundationModels, no account, ignores provider), everything else -> `ProviderNameGenerator`. `cheapest` -> `provider.namingModel(catalog:)`; other entries are literal model ids. First non-nil wins; all nil -> branch fallback, else placeholder stays. Any failure silent. Limited agent: only `apple` entries.
- Claude one-shot (#218): `--tools ""` drops only built-ins; `--strict-mcp-config` required (claude.ai connectors add ~45k tokens); `--bare` unusable (no OAuth/keychain); cwd = daemon home (no repo hooks); 30 s, no retry.
- On-device: `NamingPrompt.onDeviceInstructions` examples required (else branch came out `main-feature`).

## References (#612)

- Attachment tokens (`[Image #n]`, `[File #n]`) are removed (`NameNormalizer.withoutAttachmentTokens`) before matching, placeholders, the naming task and the re-title context; the prompt sent to the agent keeps them. A prompt of tokens only is thin.
- Unset `sessions.autoName.references` -> `ResolvedAutoName.builtInReferences` (`/cmd <n>`, `/cmd #<n>`, `#<n>`; label `#{id}`) via `matchReferences`; `[]` turns it off. `references` = configured list (Settings shows it).
- A configured `resolve` wins. Only a match on `builtInReference` whose prompt says nothing else (remainder bare: `/ptr:issue 596`, `#596`; a prompt with words never looks up an incidental `#2`) runs `ReferenceResolving.resolveIssue`: `gh issue view N --json title,body,labels,issueType` (one request; a `gh` or server that doesn't know `issueType` is asked again without it) in the workspace, 5 s, gh's own remote check; title + body <=1200 chars -> `NamingPrompt.issueTask`, body fenced as reference data, fence markers defused by `NamingPrompt.fenced`. A title's leading area (`Capture: …`) gets a line saying it is no action (`area(ofIssueTitle:)`): the on-device model took it for the verb.
- Issue kind (`ResolvedIssue.Kind`: type, else labels; only the enum reaches the prompt, never label text) adds a line saying which verb fits: without it the on-device model titled features and tasks "Fix …". Check a wording change against the real on-device model: "Show" among the title rule's verbs, or a bug line without "start with Fix", gave "Show … Issue" for bugs; a "something broken starts with Fix" hint for an issue of unknown kind gave "Fix …" for features. A task or feature whose own title starts with Fix gets no kind line (an exception in words is ignored).
- Command instructions (#835, `NameNormalizer.commandInstructions`): a built-in match that is the leading command's argument (`/ptr:issue 596. Proceed…`, `/cmd #596, then …`; argument = id, optional `#`, trailing `.,;:!?`) is looked up whatever follows; the rest goes to the one-shot after the issue, fenced as "instructions to the agent (how to work, not what the work is)". Placeholder ignores them (`Issue #596`, branch `596-issue`). Unresolved -> thin (marker armed). A reference anywhere else keeps the bare-only rule.
- Request for an issue (`implement #50`, `can you look into issue #45?`; `requestInstructions`, reached through `commandInstructions`): only `requestWords` before `#N`, and after it only such words, or a new sentence, line or `then …` (= the instructions). Treated like `/cmd N`. Unresolved, it never reaches a model, re-titles off included; an agent keeps its excerpt. Any other word (`fix #2 in the parser`) is a subject: named from the words. Naming only: `PromptWorkItem` still takes no number from a sentence (ADR 0066).
- Issue prompt (`Work on #42: Login fails`, `IssuePrompt`, My issues; `issueTitle`): only `requestWords` before `#N:` -> the placeholder is the words after it (`Login fails (#42)`, branch `42-login-fails`).
- Resolved = not thin: named at create, no marker. Unresolved -> thin path (placeholder `Issue #N`).
- Create-time answer check (#835, `isAcceptableName`): refuses echo, workflow and instruction words (proceed, recommendation, showstopper…) the subject never uses; subject = the prompt's task, a resolver's title, or the issue title + body (never the instructions). Also refused: a telling word of the prompt's own examples (`NamingPrompt.exampleWords`) the subject never uses. Refused -> next model -> branch fallback.

## Branch fallback (no model)

- `branchFallbackTitle` from worktree HEAD (stored branch if unreadable): last path component, leading `596-` or issue word + number (`fix-123-`) -> `#N`, other `eng-89-` -> `ENG-89`, leading date dropped, <=3 words.
- Nil for root, `main|master|develop|dev|trunk`, the daemon's placeholder branch (`isPlaceholderBranch`: exactly `branchPrefix` + prompt slug, optional `-N`) or a title equal (any case) to the name.
- Applied title-only when create-time naming lands no name and arms no marker (`applyGeneratedName` gate), and after the last re-title attempt fails (`applyRetitle` gate).

## Re-title (#303, `SessionManager+Retitle`)

- `Session.retitle{turnsLeft, renameBranch, prompt}` armed by `SessionNamer.name()` only while `namePending` for a thin prompt (nothing to name from after removing reference + leading `/command`, or bare `/cmd <token with digit>`; `NameNormalizer.isBareReference`). Armed -> no create-time generation, placeholder stays (#582: generic "Unspecified" names), except a command with no arguments (#1344).
- Command with no arguments and no reference match (`/snt:testflight`): titled at create from `NamingPrompt.commandTask` (name + host command list description, fenced) and still armed; title only, the branch waits for the re-title. No answer -> placeholder stays, no branch fallback. Once so titled, a re-title may answer it unchanged (that names the branch) and a failed last attempt applies no branch fallback.
- Placeholder of a slash-command prompt is never the raw `/…` (`NameNormalizer.slashCommand`; a path is not one): `/ptr:release-note` -> `Release Note`, `/snt:issue ABC-123` -> `Issue ABC-123`, words after the command -> their excerpt. The placeholder BRANCH stays the prompt's slug (`isPlaceholderBranch`).
- Trigger: `turnSettled` on success only (replies never re-title; a turn's first reply is a workflow step) -> `SessionNaming.retitle` (spends a turn via `beginRetitleAttempt`, title + branch, `applyRetitle` clears the marker; branch follows HEAD if the agent switched it).
- Input: `SessionNamer.retitleTask` = rules, previous title, then `RetitleContext` (person's first message, later ones newest first, agent text newest first as weak evidence; no reasoning/tools/subagents/harness lines; head+tail cut 1200 per message, person <=5000 so agent text fits, 8000 total) fenced as data. `hasAgentText` false (agent wrote nothing) -> attempt not spent.
- Answer checks (`generate(accept:)`, next model on refusal): `retitleTitle` <=40 chars; `isAcceptableRetitle` refuses echo words (session, title, previous, complete…), workflow words (board, status, PR, CI, commit, monitor…) and instruction words the person never used (command instructions don't count, `withoutCommandInstructions`), the previous title again (label stripped, any case) and any reference id.
- `turnSettled` also hands a turn to the namer while `namePending` (marker may be armed after an issue lookup); the namer queues it behind the naming. Slot busy -> remembered, run when the slot frees.
- Cleared by request-origin rename and archive. `namePending` untouched (no flicker). Limited agent -> `apple` only.

## Agent titles (#1621)

- `Agent.title` = excerpt of the prompt its conversation started with (`agentTitle(from:)`), or `agent_create`'s `name` (then no naming). `SessionNamer.start(agent:prompt:)` (own task per agent, never the session's slot) replaces the excerpt through `applyGeneratedTitle`, only while the title still is that excerpt. `Agent.name` (the person's) is never touched.
- Started by `createAgent` without a title, `titleAgent` (first prompt, also after a clear) and a session create that names no session (typed name). Under the agent's own provider, account and limit. Nothing for auto-naming off, a bare command or `/cmd <n>`.
- A session create that auto-names gives its agent the session's placeholder as title: the namer's rename (`applyGeneratedName`, `applyRetitle`) then sets both, one one-shot.

## Transcript title (#835)

- Claude resume list: the session name goes into each agent's current transcript as Claude's `/rename` line (`{"type":"custom-title","customTitle":…,"sessionId":…}`, last wins), `ClaudeTranscriptTitle.ensure` (tail 256 KiB read; appended only when the latest differs; `O_APPEND|O_NOFOLLOW`, never creates the file; workspace folder only). Via `AgentProvider.titleConversation` (default no-op) from `AgentSupervisor.titleConversations`: after every name-changing rename, and after each non-housekeeping `turnSettled` for that agent (a transcript appears only once the agent ran).
