# Sessions (SessionManager)

- `Session.unread` daemon-owned: set when a turn ends; cleared when the next starts or by `session.markSeen`. A task's progress turn (`.quietTurnStarted`/`.quietTurnEnded`, `../Agents/AGENTS.md` Woken turns) touches neither way.

## Prompt-first create + naming (#209)
- `session.create` with `prompt`: placeholder name/branch (`PromptExcerpt.make`, `<id>-<slug>`), prompt sent as typed, `promptError` on failure (never rollback), `SessionNamer` renames async via the session's own provider. `.existingBranch` must exist, not checked out elsewhere; worktree owned with nil `baseRef` marker: archive removes worktree, never the branch.
- Naming: `NameGenerating` (Daemon: `NameGeneratorRouter`); token `apple` (case-insens.) -> `OnDeviceNameGenerator` (FoundationModels, no account, ignores provider), everything else -> `ProviderNameGenerator`. `cheapest` -> `provider.namingModel(catalog:)`; other entries are literal model ids. First non-nil wins; all nil -> placeholder stays. Any failure silent. Limited agent: only `apple` entries.
- Claude one-shot (#218): `--tools ""` drops only built-ins; `--strict-mcp-config` required (claude.ai connectors add ~45k tokens); `--bare` unusable (no OAuth/keychain); cwd = daemon home (no repo hooks); 30 s, no retry.
- On-device: `NamingPrompt.onDeviceInstructions` examples required (else branch came out `main-feature`).
- `namePending`: set at create when auto-naming applies and a namer exists; answer applied only while still set, checked under the session operation guard (manual rename, archive, startup clear drop a late answer). `AutoNameSwitch` (`PERCOLATOR_AUTONAME=0`, DEBUG) disables; `TestDaemon` sets 0 unless `autoName: true`.
- References: unset `sessions.autoName.references` -> `ResolvedAutoName.builtInReferences` (`/cmd <n>`, `/cmd #<n>`, `#<n>`; label `#{id}`, no resolver) via `matchReferences`; `[]` turns it off. Match only through `matchReferences`; `references` = configured list (Settings shows it).
- Re-title (#303, `SessionManager+Retitle`): `Session.retitle{turnsLeft, renameBranch, prompt}` armed by `SessionNamer.name()` only while `namePending` for a thin prompt (nothing to name from after removing reference + leading `/command`, or bare `/cmd <token with digit>`; `NameNormalizer.isBareReference`). Armed -> no create-time generation, placeholder stays (#582: generic "Unspecified" names). Triggers -> `SessionNaming.retitle(final:)`: `turnSettled` on success = final (spends a turn via `beginRetitleAttempt`, title + branch, `applyRetitle` clears the marker; branch follows HEAD if the agent switched it); `agentReplied` (runner `.replied` = first main-thread text of a turn, not housekeeping/quiet woken; also while `namePending`) = provisional: title only, no turn spent, marker kept (`applyProvisionalRetitle`), once per session (`provisioned`). Never rename the branch mid-turn (agent may be pushing it). Slot busy -> remembered (final beats provisional), run when the slot frees. A bare reference is passed to the one-shot as its label (`#217`). Cleared by request-origin rename and archive. `namePending` untouched (no flicker). Limited agent -> `apple` only.

## Project home (#115)
- `Project.homeSessionID`: a `.root` session named after the project, made by `project.add` (`ensureHome`, one run per project). Startup `ensureHomes()` after `reconcile()`: keep stored home, else adopt oldest live root session, else create; failure logged, project homeless until restart/re-add/`project.setDefaultAccount`.
- `session.unarchive`: `notFound`; not archived `invalidRequest`; owned worktree dir gone `worktreeMissing`; pin missing from `accounts.list()` cleared (System kept); non-home drops `.home` from layout.
- After `worktrees.remove` of an owned worktree, archive starts unawaited best-effort `cleaner.clean` in a `defer` (also when later steps throw); same in `project.remove`.

## Project default provider/account
- `project.setDefault` stores provider+account in one write or neither (`providerUnavailable`/`accountUnavailable`/`notFound`). Provider change removes the User layer's `agent.model/effort/permissionMode` (local file via `apply(.remove)` + `userSettings` in the same `projectSettings.update`), then `reconcileAgents(previous)`; a refusing local file (symlink/invalid) -> its error, defaults not stored.
- `session.create` without provider uses the project default only while registered+available (`usableDefaultProvider`), else Claude; availability read once per create so account pin and provider agree.

## Project settings layers (#248)
- `Project.settings` derived, never persisted (`save` strips, load drops); only `StateStore.setSettings` sets it. `ProjectSettingsService` refreshes per project serialized and remembers `lastConfig` (-> `previous` for reconciles). Mutations go through `update(id, mutate)` = exactly one `project.upserted` per change, none for no-ops. Watcher: `../Config/AGENTS.md`.
- Per key: `effective` = applied user (local file ?? `userSettings`) ?? applied shared ?? inherited. `sharedApplied`/`userApplied` false only for an unhonoured gated `agent.permissionMode` (git-tracked or symlinked local file uses the shared gate, untracked its own; `../Config/AGENTS.md` Trust gate).
- `project.updateSetting` (`+Settings`): validate every `.set` before any write; git: Shared (`ConfigFileEditor`) then User (`GitExclude.ensureLocalFileExcluded` first); a User write flushes `userSettings` keys the file lacks (compare-and-clear), except `permissionMode` into a tracked or unhonoured local file (`keepsModeOut`). After writes (even failed): re-pin `trustedConfigHash` only if the sole difference is `agent.permissionMode` of written files and the shared gate was honoured; re-pin `trustedLocalHash` per `localRepin` (also after migration flush and `project.setDefault` removal); then `projectSettings.update`, then `reconcileAgents`.
- Migration (`+SettingsMigration`, in `Daemon.start` between `startConfigWatcher` and `refreshAllSettings`): legacy `Project.tint`/`agentDefaults` + git-project `userSettings` -> local file (existing User values win); failure -> `userSettings`, retried next start. Never writes `.percolator.json`. Legacy fields never on wire (`persistsLegacyProjectSettings`, `project.json` writer only).

## Sidebar layout
- `sidebar.apply` (<=64 ops): any throw/failed write leaves memory/file/events untouched. `sidebar` event = full effective layout, only when != `lastPublished`; `updateSession` never publishes it.

## Project removal (#242)
- `removeProject` (`+Remove`): marks `removingProjects` (second remove/create/`ensureHome` -> `notFound`; `project.add` same path -> `sessionBusy`), waits for in-flight creates + home task, claims every session guard in id order. Without `force`, live work -> `sessionBusy`, nothing stopped. Commit point = `StateStore.removeProject` (moves dir to `removed-projects/`; failure `internalError`, project kept). Guards held to the end: guard-takers fail `sessionBusy`, waiters wake and get `notFound`. Project folder never touched.
- `removeWorktrees`: owned only, never forced; unmerged branch kept `.unmerged`, uncommitted/git failure kept `.dirty`.
- `RememberedProjects` (`<home>/remembered-projects.json`, no cache): malformed entry dropped alone; unreadable/>4 MiB/`version`>1 file left alone, read empty. `removeProject` remembers trust hash/default account/provider/name BEFORE the commit (forgets on failed commit). `addProject` restores only for a NEW project id, before the home step, skipping unregistered account/provider (account re-checked after update); entry deleted only after update success. `releaseAccount` nils matching `defaultAccountID` in entries.

## Fork (#147)
- `forkSession` (`+Fork`): errors `invalidRequest`, `notFound`, `providerUnavailable` (`ProviderInfo.fork` false), `forkPointNotFound`, `worktreeMissing`, `inTerminal`. `.same` = source workspace, `baseRef: nil, owned: false` (archiving the fork never removes the source worktree; renaming either session's branch moves the shared branch). `.newWorktree`: `freeWorktreeDirectory` is picked before the per-project lock (concurrent same-name fork can lose with "path already exists"). Any failure after the transcript write removes orphan worktree, transcript, `TurnLog`, attachment copy (`discardForkCopies`). New agent: fresh UUID, source `settings`/`provider`/`accountID`, no prompt/namer, first launch `--resume <newID>`. Copies: `../Agents/AGENTS.md` Fork, `../Agents/Attachments/AGENTS.md`.

## Hand-off (terminal mode)
- `.terminal` agent: terminal with `agentID` running the provider TUI; `HistoryMirror` feeds `ConversationHub` only (no `unread`/notify/status change); prompts refused `inTerminal`.

## Queue dispatch
- `agent.prompt` queues while a turn runs or queue non-empty; `+Queue` dispatches one head per successful `turnSettled` under the operation guard. Unsuccessful end (interrupt, failure, exit, limit) or missing/terminal session pauses; archived session drops the queue; a new send resumes.
- `agent.queueSendNow`: during a turn it interrupts and arms the prompt id (`sendNowArmed`); the turn's end starts it whatever the outcome, if still queued. Prompt beside a queue waits for the guard (`claimForPrompt`) instead of `sessionBusy`. `/clear` and restart account switch drop the queue.
- Prompt validation (before guard): >`AttachmentLimits.maxPerPrompt`, number <1/repeated, or blank text without attachments -> `invalidRequest`; under the guard `checkAttachments` (`attachmentNotFound`). `markSent` runs in `AgentSupervisor.startTurn` after every refusal (`../Agents/Attachments/AGENTS.md`). A queued head with a vanished attachment fails dispatch, pauses, publishes a warning `AgentNotice`.

## Restart when idle (#494, ADR 0006; `+Drain`, `Server/DaemonDrainer`)
- Blockers (1 s poll): running turn without pending request, housekeeping turn, running task, session with a held guard; never hand-offs/terminals. No timeout.
- `draining`: new turns queue; any new turn-start path must check it. Idle or any stop (`takeOver`) -> `holdQueuesForRestart` (`resume:true`).
- Continuation (`ContinuationRules`): `TurnKind.continuation` after serving, then held queues. Once: mark `<project dir>/continuing/<agent>`, cleared on settle; found at start = skip.

## Browser tabs
- `Session.browserTabs` daemon-owned (`BrowserTabs` rules; one save, one `session.upserted`). Live fields (`loading`, `canGoBack/Forward`, `contextID`, `viewport`, `agentActive`) memory only: `save` strips (`withoutLive`), only `setBrowserLive` sets them (publishes `browser.tabState`, no `upserted`). `contextID` stripped for remote/tool connections. Writer: `BrowserService` (`../Browser/AGENTS.md`).
- Gate (`DaemonServer+Browser`): `browser.*` must name a `BrowserTarget` (else `invalidRequest`); remote needs `sub session:<owner>` (`notSubscribed`).
- `browser.open`: "" = new tab; else reuse same-URL tab. Max 32 tabs; URL http(s) with host <=8 KiB. Host url/title reports (`StateStore.updateBrowserTab`, internal): no `title` = commit (stores URL, clears title); with `title` applied only if URL == stored URL. `appearance` persisted (`browser.setAppearance`: one save + one `upserted`, same value no-op, unknown tab `notFound`). Favicon: `../Browser/AGENTS.md`.
## Layout reveal (#67)
- `layout.reveal` -> `StateStore.revealTab` (one actor turn): unknown session/tab not in layout `notFound`, archived `invalidRequest`; collapsed region holding it un-collapsed via `applyLayout` (saved, `session.upserted` first), then `layout.revealed`. Nothing else stored.

## Simulator tabs (#290)
- `Session.simulatorTabs`: `simulator.openTab` reuses same-udid tab, else new (max 8); `setTabDevice` canonical UUID only; never touches `SimulatorService`.
- `closeTab` of a browser/simulator/preview tab drops its record unless the batch's final layout shows it.
