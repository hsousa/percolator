/// Version of the daemon ⇄ client wire protocol. Peers connect when each one's `current` is at least the other's
/// `minimumPeer` (`ProtocolWindow`, ADR 0036); below it `hello` is refused with `versionMismatch`. Bump `current` on ANY
/// wire addition: a request method, result kind, event name, envelope type, agent event type or data-frame layout.
/// `WireSurfaceTests` pins each version's surface; `ProtocolWindowGuardTests` keeps `minimumPeer...current` additive.
/// 5: `layout.apply`, `Session.layout`
/// 6: `agent.history`, `history`, agent events `truncated` and `streamDropped`, `ConversationSnapshot.firstIndex`/`hasMore`
/// 7: `diff.subscribe`/`diff.unsubscribe`/`diff.file`, `diffSummary`/`diffFile` results, the `diff` envelope, `session.markSeen`, `project.setTint` (and the since-removed terminal move, 142); `Session.unread`, `Project.tint`; error codes `notAGitRepo`, `turnActive`, `invalidTint`
/// 8: `account.list`/`account.create`/`account.rename`/`account.remove`/`account.refresh`/`account.loginTerminal`, `session.setAccount`, `project.setDefaultAccount`, `accounts`/`account` results, the `accounts` event; `Account`, `Session.accountID`, `Project.defaultAccountID`, `Snapshot.accounts`, `SessionCreateParams.accountID`; error codes `accountLocked`, `accountUnavailable`, `accountExists`
/// 9: error code `accountInUse`
/// 10: `account.login`/`account.loginSubmitCode`/`account.loginCancel`, the `accountLoginURL` result, the `account.loginNeedsCode`/`account.loginResult` events, `AccountLoginParams`/`AccountLoginCodeParams`/`AccountLoginResult`; `account.loginTerminal` removed
/// 11: `Agent.turn`
/// 12: `Welcome.epoch`
/// 13: `pairing.approve`/`pairing.deny`/`device.list`/`device.revoke`/`remote.status`, `pairing`/`devices`/`remoteStatus` results, the `pairing.requested`/`pairing.result`/`devices` events; `Device`, `PairingInfo`, `PairingResult`, `RemoteStatus`, `Hello.transport`/`deviceName`; error codes `pairingBusy`, `notPaired`; `sub`/`unsub` and `Topic` (`session:<id>`)
/// 14: `AgentSessionInfo.effort`
/// 15: the remote Noise handshake carries the initiator's nonce commitment (`SHA256(n)` in message 1, `n` in message 3); a 13 peer fails the handshake
/// 16: `RemoteStatus.pendingPairing`
/// 17: `invitation.create`/`invitation.cancel`, the `invitation` result, the `invitation.result` event; `Invitation`, `InvitationProof`, `InvitationResult`, `Hello.invitation`, `RemoteStatus.invitation`/`invitationOnly`; error codes `invitationInvalid`, `invitationExpired`, `invitationUsed`, `remoteUnavailable`
/// 18: `remote.configure`/`remote.interfaces`, the `remoteInterfaces` result; `RemoteConfigureParams`, `RemoteInterface`, `RemoteStatus.bind`/`port`/`bindFailures`
/// 19: `Welcome.routes`
/// 20: the invited remote Noise handshake, `Noise_XXpsk0` keyed by the invitation token (message 1 is `id ‖ e ‖ payload`, 96 bytes), and the one-byte `.control` refusal frame (#176)
/// 21: `LayoutApplyParams.ops` (an atomic batch) replaces `op` (#80)
/// 22: `session.previewWorkspace`, the `workspacePreview` result; `SessionPreviewParams`, `WorkspacePreview` (#116)
/// 23: agent event `limitReached`, `AgentLimit`, `Agent.limit` (#138)
/// 24: agent event `taskUpdated`, `AgentTask`, `Conversation.tasks`; `task.output`/`task.stop`, the `taskOutput` result, `Surface.tasks` (#136)
/// 25: agent settings/effective/context, project agent defaults, host usage (with the account's plan) and model catalog (agent.setSettings, project.setAgentDefaults, the `agent` result, usage, modelCatalog events) (#139)
/// 26: `ProtocolError.mismatch` (daemon version, protocol and, on the local socket, running terminals/busy agents) on `versionMismatch` (#77)
/// 27: project grouping (projects.setGrouping, the projectGrouping result, the projects.order event; ProjectGrouping, ProjectOrder, Snapshot.projectGrouping) (#69)
/// 28: error code invalidBranchName (#117)
/// 29: event remote.status; Device.connected, RemoteStatus.hostKey (#182)
/// 30: `agent.clear` (answers the `agent` result), agent event `conversationCleared` (#122)
/// 31: Agent.runningTasks (#137)
/// 32: `sentAt` on `UserMessage`, `AssistantBlocks` and `AssistantMessage` (#146)
/// 33: agent event `queueChanged`, `PromptQueue`, `Conversation.queue`; `agent.queueSendNow`/`agent.queueCancel`/`agent.queueTake`, the `queueTaken` result (#148)
/// 34: account.setDefault, the defaultAccount result, the accounts.default event; DefaultAccount, SetDefaultAccountParams, Snapshot.defaultAccountID; Project.defaultAccountID "default" is an explicit Default, nil inherits (#142)
/// 35: Project.slashCommands, Snapshot.slashCommands, the slashCommands event (#197)
/// 36: daemon.shutdown, the daemon.stopping event; DaemonShutdownParams, DaemonStopping (#110)
/// 37: session.create prompt/autoName answered by sessionCreated, session.rename, project.branches (branches result), WorkspaceRequest.existingBranch, SessionPreviewParams.prompt, WorkspacePreview.name/autoNamed, Session.namePending; error codes branchExists, branchCheckedOut (#209)
/// 38: Project.homeSessionID, Surface.settings, project.rename + ProjectRenameParams (#115)
/// 39: ProviderID, Agent.provider, SessionCreateParams.provider, Project.defaultProvider, ProviderInfo + Snapshot.providers/modelCatalogs/slashCommands per provider, providers event, UsageWindow.durationMinutes, providerUnavailable (#220); also Agent.conversationID/previousConversationIDs (were claudeSessionID/previousClaudeSessionIDs), AgentSessionInfo.conversationID, ModelInfo (was ClaudeModel), per-provider modelCatalog/slashCommands event payloads; AccountCreateParams.provider, SetDefaultAccountParams.provider, DefaultAccount.provider, Snapshot.defaultAccountIDs (#221); ProviderInfo.icon (#230); project.setDefault + SetProjectDefaultParams (#231); System accounts `default`/`default:<provider>` listed in Snapshot.accounts; Surface.home, session.unarchive, ProtocolError.Code.worktreeMissing (#216)
/// 40: Agent.turnStartedAt, Agent.pendingRequest, Session.git (#237, #195, #196)
/// 41: SetAccountParams.restart (#140)
/// 42: host.browse + HostBrowseParams, the hostDirectory result (HostDirectory, HostEntry, ProjectFolder, HostRepository), ProtocolError.Code.permissionDenied (#208)
/// 43: link.preview + LinkPreviewParams, the linkPreview result, LinkPreview/LinkPreviewKind/LinkPreviewState, previewUnavailable (#228)
/// 44: Snapshot.fullDiskAccess, host.checkAccess request, hostAccess result, host.access event (#243)
/// 45: project.remove + ProjectRemoveParams, the projectRemoved result (ProjectRemoval, KeptWorktree), the project.removed event (ProjectRemoved) (#242)
/// 46: slots.subscribe/unsubscribe/prioritize/cancel, slotSnapshot result, slots envelope (#192)
/// 47: agent event `notice`, conversation item `notice`, `AgentNotice` (#246)
/// 48: files.list/files.read/files.search/files.subscribe/files.unsubscribe (FilePathParams, FileSearchParams), results fileListing/fileContent/fileSearch (FileListing, FileEntry, FileContent, FileSearchResult), the files envelope (FilesChanged), Surface.files, ProtocolError.Code.outsideWorkspace, ProtocolError.Code.notSubscribed (#226)
/// 49: project settings layers, project.updateSetting, configFileInvalid; removed project.setTint/setAgentDefaults (#248)
/// 50: Surface.browser, BrowserTab + Session.browserTabs, browser.open + BrowserOpenParams (the browserTab result), browser.update + BrowserUpdateParams (#255)
/// 51: session.fork + SessionForkParams/ForkWorkspace (answered by sessionCreated), ProviderInfo.fork, ProtocolError.Code.forkPointNotFound (#147)
/// 52: ProjectSettings.resolvedIcon, project.iconImage/importIcon/iconCandidates (#133)
/// 53: attachment.begin/finish/cancel/read (AttachmentBeginParams, AttachmentUploadTarget, AttachmentReadParams), results attachmentUpload/attachment/attachmentData (AttachmentUpload, AttachmentInfo, AttachmentData), FrameKind.upload (UploadChunk), PromptAttachment (number, id, info) on agent.prompt/UserMessage/QueuedPrompt/QueueTaken, attachmentTooLarge/attachmentNotFound (#130)
/// 54: ports.subscribe/ports.unsubscribe (SessionTarget → accepted), pushed `ports` envelope (PortsSnapshot{sessionID,servers}), DiscoveredServer, ServerSource (#257)
/// 55: Hello.token, ClientKind.tool (#258)
/// 56: port.open/port.close, the portOpened result, the portClosed envelope, PortWire (data frames with the top stream-id bit are port bytes; `offset` is a credit counter), ProtocolError.Code.portRefused/portLimit (#259)
/// 57: every wire/persisted date encodes as ISO 8601 with fractional seconds (`...:00.250Z`) (ms precision; decode also accepts whole-second) (#36)
/// 58: SlashCommandDetail, Snapshot.slashCommandDetails, slashCommands event details (#269)
/// 59: notifications.subscribe (NotificationsSubscribeParams, answered accepted), the notification envelope (HostNotification, HostNotificationApproval), NotificationKind (#177)
/// 60: simulator surface requests and results (#24).
/// 61: NotificationKind.terminal, HostNotification.terminalID/title/body (#194)
/// 62: AccountUsage.modelWeekly, ModelUsageWindow (#300)
/// 63: Session.retitle (Retitle{turnsLeft, renameBranch, prompt}) (#303)
/// 64: simulator attach result, video lane data frames (#289).
/// 65: host.setSetting, Snapshot.hostSettings, host.settings, Device.isCurrent, remote requests open to paired devices (#212)
/// 66: sidebar.apply, the sidebarLayout result, the sidebar event, Snapshot.sidebar, Project.createdAt; removed projects.setGrouping, projectGrouping, projects.order, Snapshot.projectGrouping, ProjectGrouping, ProjectOrder (#304)
/// 67: Surface.simulator + SimulatorTab/Session.simulatorTabs, simulator.subscribe/unsubscribe (simulator envelope: SimulatorState, SimulatorDeviceState, SimulatorWorkerStatus, SimulatorSettingValues), simulator.recover/button/rotate/erase/openTab/setTabDevice, the simulatorTab result, SimulatorScreenshot.attachment (#290)
/// 68: simulator.uiTree/app/text, the simulatorUITree result, SimulatorUITree/SimulatorUIElement/SimulatorAppAction/SimulatorAppParams/SimulatorTextParams (#291)
/// 69: BrowserTab live fields (loading/canGoBack/canGoForward/contextID/viewport/agentActive), BrowserViewport, browser.navigate/back/forward/reload/geometry/input/zoom/control (BrowserTabTarget/BrowserNavigateParams/BrowserGeometryParams/BrowserInputParams/BrowserZoomParams), the browserViewport result, the browser.tabState event (BrowserTabState), browserUnavailable/browserTaken (#319)
/// 70: simulator.fold (SimulatorFoldParams), SimulatorDeviceState.foldable/hinge (#293)
/// 71: BrowserGeometryParams.x/y/below, the browser.viewer event (BrowserViewerEvent, BrowserViewerKind, BrowserCaret, BrowserTextRange, BrowserHostKeyUnhandled) (#323)
/// 72: browser.viewer.attach (BrowserViewerAttachParams), browser.native.answer (BrowserNativeAnswerParams, BrowserNativeAnswer index|paths|allow|dismiss), BrowserViewerKind menu/fileChooser/permission/nativeCancelled (BrowserMenu, BrowserMenuKind, BrowserMenuItem, BrowserFileChooser, BrowserFileMode, BrowserPermission) (#344)
/// 73: browser.input args form type=magnify (BrowserHostInput.Magnify, MagnifyPhase begin|change|end|cancel; |magnification| <= 10) (#345)
/// 74: browser.media.attach/detach (BrowserMediaAttachParams/BrowserMediaDetachParams), the browserMedia result (BrowserMediaAttached), the browser.media.ended envelope (BrowserMediaEnded, BrowserMediaEndReason), BrowserInputParams.remote (BrowserRemoteInput) + the browserSelection result (BrowserSelection), lane frame flags refresh/region (LaneRegion) and start options (LaneStartOptions) (#317)
/// 75: simulator.frameImage (SimulatorFrameImageParams, the simulatorFrameImage result SimulatorFrameImage), SimulatorDeviceState.frames (SimulatorFrame, SimulatorFrameScreen, SimulatorFrameRect, SimulatorFrameButton) (#351)
/// 76: browser.cdp (BrowserCdpParams), the browserCdp result (BrowserCdpResult, BrowserCdpError), ToolResult.images (ToolResultImage) (#318)
/// 77: browserSites.list|revoke|answer|clear, browser.approval + browser.approval.resolved events, browserSiteGrants result (BrowserSiteGrantList{grants, persisted?}), error codes siteDenied/approvalRequired, NotificationKind browserApproval (#321)
/// 78: simulator.screenshot.read (SimulatorScreenshotReadParams), the simulatorScreenshotChunk result (SimulatorScreenshotChunk), SimulatorScreenshot.full (SimulatorFullCapture) (#312)
/// 79: port tunnel removed (port.open/port.close, portOpened, portClosed, PortWire, error codes portRefused/portLimit; top-bit stream ids stay reserved and dropped), browser.update removed (BrowserUpdateParams), browser.setAppearance (BrowserSetAppearanceParams), BrowserTab.appearance (BrowserAppearance) (#320)
/// 80: BrowserTab.favicon (BrowserFavicon: PNG, <= 16 KiB) (#398)
/// 81: layout.reveal (LayoutRevealParams), the layout.revealed event (#67)
/// 82: attachment.derive (AttachmentDeriveParams, answered attachment), ImageSizePreset, SimulatorScreenshotParams.imageSize, SimulatorScreenshot.attachmentSource, ProjectSettingKey attachments.imageSize + ProjectUserSettings.imageSize (#271)
/// 83: QuestionOption.preview, PermissionDecision.answers([QuestionAnswer]) replacing answer([String: String]), ToolResult.questionAnswers (#407)
/// 84: browser.inspector.open/close (BrowserTabTarget), BrowserTab.inspector (BrowserInspector), BrowserSurface page|inspector as `surface` on BrowserGeometryParams/BrowserInputParams/BrowserViewerAttachParams/BrowserMediaAttachParams/BrowserViewerEvent (#416)
/// 85: providers.check (answered providers), agent.setProvider (AgentSetProviderParams), error code conversationStarted, ProviderInfo.unavailableKind (ProviderUnavailableKind) + searchedPath, host settings claude.binaryPath/codex.binaryPath (#457)
/// 86: files.readRange (FileRangeParams, answered fileChunk), files.watch/unwatch (FilePathParams) + `file` envelope (FileChanged, FileChange), FileContent kind oversized, ErrorCode fileTooLarge; files.read/readRange/watch accept absolute paths the session's agents touched (#474, ADR 0004)
/// 87: Hello.personTicket (PersonTicket), person.approval.answer (PersonApprovalAnswerParams), the person.approval (PersonApprovalRequest) + person.approval.resolved events, error codes personRequired/personDenied (#488, ADR 0005)
/// 88: Surface.preview (PreviewTabID) + PreviewTab/Session.previewTabs, preview.open (PreviewOpenParams, answered previewTab) (#475, ADR 0004)
/// 89: Hello.restartWhenIdle, DaemonShutdownParams.whenIdle, daemon.cancelDrain, the daemon.drain event (DaemonDrainEvent), Snapshot.drain + VersionMismatch.drain (DaemonDrain, DrainBlocker) (#494, ADR 0006)
/// 90: BrowserMediaDetachParams.surface; `browser.media.attach` serves `surface: inspector` (#418)
/// 91: Device.kind (ClientKind, tolerant) (#433)
/// 92: browser.input `key` takes the modifier key codes 0x36-0x3E (no chars/repeat/calls, down iff its bit is in mods),
///     `mods` bit 16 = Caps Lock on on every input type and in key.unhandled (#373)
/// 93: the `nonce` envelope (ConnectionNonce), sent first on a local connection; a person ticket redeems only on the
///     connection whose nonce it was issued for (#515, ADR 0007)
/// 94: BrowserApprovalRequest.asker (optional, nil = the session's agent): an unverified local caller's prompt names it
///     (#547)
/// 95: Welcome.unverified (optional, true only for a local connection the person gate counts as an unverified caller)
///     (#561)
/// 96: PairingInfo.quiet (optional: show without a notification), error code `pairingPaused` (a source cooling down
///     after a denied, expired or dropped pairing) (#524, ADR 0007)
/// 97: agent event `toolActivity` (`ToolActivity`: a running tool's elapsed time and permission check),
///     `Conversation.toolActivity` (optional, omitted while empty) (#586)
/// 98: error code `branchUnmerged` (`session.archive` of a worktree whose branch has unmerged commits; `workspaceDirty`
///     is uncommitted changes only) (#656)
/// 99: `slots.follow`/`slots.unfollow` (`SlotFollowParams`) -> `slotTimeline` (`SlotTimelineSnapshot`) + `slots.timeline`
///     envelopes (`SlotTimelineDelta`); `slots.timelines` -> `slotTimelines` (`[SlotTimelineSummary]`) (#706, ADR 0013)
/// 100: event `session.removed` (`SessionRemoved`): a session inserted as `.creating` whose workspace couldn't be made (#667)
/// 101: event `agent.context` (`AgentContext`): one agent's context usage, no longer a `session.upserted` (#630)
/// 102: `session.visible` (`SessionVisibleParams`) -> `.accepted`: the sessions a connection shows (#728)
/// 103: `project.emptyWorktreePool` (`ProjectTarget`) -> `worktreePool` (`WorktreePoolCounts`), `Project.worktreePool`,
///     `ProjectSettingKey` `worktrees.reuse.enabled|maxFree|idleDays|wipe`, `ProjectSettingValue` bool/int/strings (#750)
/// 104: `SlotJob.memoryWait` (`SlotMemoryPressure`, optional): a waiting job only the xcslot memory gate holds (#696)
/// 105: `SlotJob.folderWait` (`SlotFolderWait{folder, holderID}`, optional): a waiting job whose build folder another job
///     holds (#815)
/// 106: event `disk.lowSpace` (`DiskLowSpace`): the low-space monitor reclaimed or stays low, once per episode (#803)
/// 107: `HostSettings.agentDefaults|cliDefaults|legacyAgentDefaults` (optional), `HostSettingKey`
///     `<provider>.model|effort|permissionMode`: host-wide agent defaults per provider (#668)
/// 108: `AgentNotice.toolUseID` (optional): a notice about one tool call, e.g. Claude's auto mode denying it (#812)
/// 109: `disk.usage` (`DiskUsageParams`) -> `diskUsage` (`DiskUsage`), `disk.reclaim` (`DiskReclaimParams`) -> `diskReclaim`
///     (`DiskReclaimResult`), event `disk.usageProgress` (`DiskUsageProgress`) (#804)
/// 110: `usage.refresh` (`AccountTarget`) -> `.accepted`: re-read an account's usage when a usage popover opens;
///     `AccountUsage.modelWeeklyUpdatedAt` (optional) (#826)
/// 111: session-scoped disk (ADR 0018): `DiskUsageParams.sessionID`, `DiskReclaimParams.sessionID`,
///     `DiskVolumeUsage.lowSpaceBytes`, `DiskCheckoutUsage.disposablePaths`, `DiskReclaimEntry.paths` (all optional) (#810)
/// 112: `slashCommands.used` (`SlashCommandUsedParams`) -> `.accepted`, event `slashCommandUsage`
///     (`ProviderSlashCommandUsage`), `Snapshot.slashCommandUsage` (`SlashCommandUse`, optional): slash command usage
///     per host (#824)
/// 113: event `disk.lowSpaceState` (`DiskLowSpaceState`), `Snapshot.lowSpaceVolumes` (`DiskLowVolume`, optional): the
///     volumes below `disk.lowSpace` now (#806)
/// 114: `SessionArchiveParams.ifIdle|stopWork` (optional), error `workRunning`: archive unasked unless work runs (#836)
/// 115: `project.trustFile` (`TrustFileParams`) -> `trustFile` (`TrustFile`, `TrustFileVersion`): a Claude project file a
///     trust review lists, now and as approved (#744)
/// 116: `ProjectSettingKey` `sessions.defaultWorkspace` (`DefaultWorkspace` worktree|root, git only) (#874)
/// 117: `SessionCreateParams.settings` (`AgentSettings`, optional): New Session's model/effort/mode, set before the first
///     prompt (#866)
/// 118: no project home (ADR 0020): `Project.homeSessionID` and `Surface.home` removed (an older `home` tab decodes as
///     `.unknown`) (#893)
/// 119: `agent.compact` (`AgentCompactParams`) -> `agentCompact` (`AgentCompactResult`): queue a compaction behind the
///     running turn, then a continue prompt (#905)
/// 120: pending core agent attachments (ADR 0021): `AttachmentBeginParams.projectID`, `SessionCreateParams.agentID|attachments`
///     (optional), `attachment.movePending` (`AttachmentMovePendingParams`) and `attachment.discardPending`
///     (`AttachmentDiscardPendingParams`) -> `.accepted` (#907)
/// 121: `ProjectSettingKey` `agent.autoCompactAfter|idleCompaction` (int/bool, git only), `HostSettingKey` the same keys,
///     `HostSettings.autoCompactAfter|idleCompaction` (optional) (#911)
/// 122: `session.report` (`SessionReportParams`) -> `.session`, `Session.outcome` (`SessionOutcome`, optional),
///     `NotificationKind` `reportedDone|reportedBlocked|reportedFailed` (#698)
/// 123: `session.spawn` (`SessionSpawnParams`) -> `.sessionCreated`, `session.spawnApproval.answer` -> `.accepted`,
///     `session.revokeSpawnBudget` -> `.session`, events `session.spawnApproval|.resolved`, `Session.parentID|spawnBudget`
///     (optional) (#699)
/// 124: `session.detach` (`SessionTarget`) -> `.session` (person-only; clears `Session.parentID`) (#704)
/// 125: `ProjectSettingKey`/`HostSettingKey` `agent.autoResumeOnLimit` (bool, git only for projects),
///     `HostSettings.autoResumeOnLimit` (optional) (#912)
/// 126: `session.list` (`SessionListParams`) -> `.sessionDigests`, `session.send` (`SessionSendParams`) -> `.sessionSent`,
///     `session.heldMessage.answer` -> `.accepted`, events `session.messageHeld|.resolved` (#701)
/// 127: `session.stop` (`SessionTarget`) -> `.session`: interrupts every agent's turn in a session; a tool may stop and
///     archive (`session.archive`, never forced) only its own attached children (#702)
/// 128: agent event `compaction` (`CompactionActivity`: active + start), `Conversation.compaction` (optional, omitted
///     while nil): the live "compacting" state of an agent (#910)
/// 129: `browser.open` optional `path`: a local file opened as a file:// page (ADR 0022, #929)
/// 130: `SessionCreateParams.sessionID` (optional): the client mints the new session's id, so it can select it as soon as the
///     `.creating` event lists it
/// 131: spawn budget = one total (ADR 0023, #940): `SpawnBudget.maxConcurrent` gone (an older stored one decodes, ignored),
///     `SpawnApprovalAnswer` `allowOnce|allowBudget` -> `allow`, `SpawnApprovalRequest.suggestedMax|suggestedMaxConcurrent`
///     gone, `HostSettingKey.spawnBudget` (`sessions.spawnBudget`), `HostSettings.spawnBudget` (optional)
/// 132: `SessionSpawnParams.model|effort` (optional, #938): the child's own model/effort pick; `SessionDigest.model|effort`
///     (optional): what a session's first agent was given
/// 133: `SessionSpawnParams.completion` (optional): what the parent wants in the child's `session_report` (#943)
/// 134: `browser.navigate` optional `path`: the address bar's local file, opened as a file:// page (ADR 0022, #931)
/// 135: `Agent.modelProblem` (`AgentModelProblem{model?, source}`, optional), `HostSettings.unavailableModels` (optional),
///     `HostSettingKey.agentModel` (`agent.model`) (#814)
/// 136: `BrowserViewerKind.status` (`browser.viewer` kind `status`: the hovered link's URL) (#957)
/// 137: `AgentPromptParams.declining` (optional, #930): a typed message declines the pending request and goes next
/// 138: `HostSettings.browserPublicSites` (optional) + `HostSettingKey.browserPublicSites` (`browser.publicSites`, `ask`|`allow`,
///     #962)
/// 139: `RemoteStatus.networks`, `RemoteConfigureParams.networks`, `RemoteInterface.subnet` (all optional, #967): remote
///     access listens on allowed networks (`tailscale` or a CIDR subnet)
/// 140: `Welcome.lanSubnets` (optional, #969): the LAN subnets of the host's address routes; the pairing link carries them
///     too (`s=`), so clients skip a LAN address on a network they aren't on
/// 141: `HostSettings.name` (optional) + `HostSettingKey.hostName` (`host.name`, string|unset, #974): the daemon's own name
/// 142: an agent's conversation no longer moves to a terminal (ADR 0026, #997): its two requests, `Agent.mode`,
///     the terminal's agent id, its error code and its provider capability are gone
/// 143: `ToolResult.omittedBytes` (optional, #868: tool output cut to head + tail), `DiskUsage.databaseBytes` +
///     `databaseBackupBytes` (optional, #868: the daemon database and its backups)
/// 144: `HostSettings.xcslotSimIsolation` (optional) + `HostSettingKey.xcslotSimIsolation` (`xcslot.simIsolation`, bool,
///     #1016): per-checkout simulators for shimmed test runs
/// 145: `simulator.ensure` (+ result `simulatorDevice`) and `SimulatorDevice.ownedBySession` (optional, #1017)
/// 146: `HostSettings.xcslotSimIdleShutdownMinutes` (optional) + `HostSettingKey.xcslotSimIdleShutdownMinutes`
///     (`xcslot.simIdleShutdownMinutes`, int|unset, #1018): idle per-checkout simulators are shut down
/// 147: `TurnResult.endedAt` + `cacheTTL` (optional, #869: history served from the daemon database), error code
///     `conversationUnavailable` (#869: fork after the provider deleted its copy)
/// 148: `history.search` (`HistorySearchParams`) -> `.historySearch` (`HistorySearchResults`, #870)
/// 149: `DiskUsage.vmImages` (`DiskVMImage`), `DiskCheckoutUsage.vmResultsNotIgnored` (optional), reclaim kind
///     `vmImage` with `DiskReclaimItem.build` (optional, #1044)
/// 150: `vmImage.status`/`setup`/`cancel`/`delete` (`VMImageDeleteParams`) -> `.vmImage` (`VMImageState`, `VMImage`,
///     `VMImageProgress`), event `vmImage.updated`, `Snapshot.vmImage` (optional, #1045)
/// 151: `project.setXcode` (`ProjectXcodeParams`), `session.setXcode` (`SessionXcodeParams`), `xcode.list` -> `.xcodes`
///     (`XcodeList`, `XcodeInstall`), `Project.xcode`, `Session.xcode` (optional, #1066)
/// 152: spawn consent is a declared plan (ADR 0032, #1069): `session.plan` (`SessionPlanParams`) -> `.spawnPlan`
///     (`SpawnPlan`), `session.spawn` may answer `.spawnPending` (`SpawnPending`), `session.plan.answer`
///     (`SpawnPlanAnswerParams`) -> `.accepted`, `session.revokePlan` -> `.session`, `project.setPlanApproval`
///     (`ProjectPlanApprovalParams`) -> `.project`; `Session.plan|spawnGrant`, `Project.planApproval`,
///     `HostSettings.planApproval|maxLiveChildren`, `HostSettingKey.planApproval|maxLiveChildren` (all optional). Gone:
///     `session.spawnApproval.answer`, `session.revokeSpawnBudget`, events `session.spawnApproval|.resolved`,
///     `SpawnBudget`/`Session.spawnBudget` (an older stored one decodes, ignored), `HostSettings.spawnBudget`,
///     `HostSettingKey.spawnBudget`
/// 153: `vmImage.setup` params (`VMImageSetupParams`, optional), `VMImageProgress.xcode`, `VMImageState.sourceNeeded`
///     (`VMImageSourceNeeded`), all optional (#1067)
/// 154: `project.setUITestsScreen` (`ProjectUITestsScreenParams`) -> `.project`, `Project.uiTestsScreen` (optional),
///     `host.setUserShims` (`HostUserShimsParams`) -> `.accepted` (#1011)
/// 155: `TurnResult.hitLimit` (optional, only true kept, #1079)
/// 156: `SlotJob.toolUseID` (optional, #1101)
/// 157: `SlotJob.outsideAgents` (optional, #1110)
/// 158: `push.register`/`push.unregister`, `PushRegisterParams`, `Device.push` (`DevicePush`, optional), error code `pushRelayNotAllowed` (#1125, ADR 0033)
/// 159: `SessionOutcomeState.handoff`, `NotificationKind.reportedHandoff`, `SessionReportParams.confirm` (optional), error
///     code `reportUnconfirmed` (#1120: a `done` with work left in the checkout needs a confirm)
/// 160: cross-project spawns (#1132, ADR 0034): `SessionSpawnParams.projectID`, `SpawnPlanDraftItem.projectID`,
///     `SpawnPlanItem.projectID`, `SessionDigests.projects` (`ProjectDigest`), all optional
/// 161: `client.activity` (`ClientActivityParams`, `ClientActivityState`, `ClientActivityRules`) -> `.accepted`,
///     `HostSettings.pushAwayAfterMinutes|pushLockCountsAsAway`, `HostSettingKey.pushAwayAfterMinutes|pushLockCountsAsAway`
///     (all optional, #1127)
/// 162: `push.test` (`PushTestParams`) -> `pushTest` (`[PushTestResult]`, `PushTestOutcome`), `DevicePush.lastSentAt|
///     lastResult|lastError` (`PushDeliveryResult`, all optional), `NotificationKind.test` (#1131)
/// 163: protocol window (#1142, ADR 0036): `Hello|Welcome|VersionMismatch.minimumPeer` (optional), error code `unsupported`
/// 164: `history.read` (`HistoryReadParams`) -> `historyRead` (`HistoryReadPage`, `HistoryReadEntry`, `HistoryReadTool`,
///     `HistoryReadRole`), `HistorySearchHit.sessionName|projectName|archived` (optional) (#1150, ADR 0037)
/// 165: `diff.blob` (`DiffBlobParams`, `DiffBlobSide`) -> `diffBlob` (`DiffBlob`) (#1153)
/// 166: diff scopes (#1154): `diff.subscribe|unsubscribe` take `DiffSubscribeParams` (`scope`, `DiffScope`), `diff.commit`
///     (`DiffCommitParams`) -> `diffSummary`, `DiffSummary.scope|commit|commits|commitsTruncated` (`DiffCommit`),
///     `DiffFileParams|DiffBlobParams.scope|commit`, `Session.startHead` (all optional)
/// 167: editor buffers (#1168, ADR 0038): `editor.open` (`EditorOpenParams`) -> `editorOpened` (`EditorOpened`,
///     `EditorBuffer`, `EditorReadOnlyReason`, `EditorLineEnding`), `editor.edit` (`EditorEditParams`) -> `editorEdited`
///     (`EditorEdited`), `editor.close` (`EditorBufferTarget`) -> `.accepted`; envelopes `editor.ops` (`EditorOps`, `TextOp`)
///     and `editor.state` (`EditorState`)
/// 168: `ClientActivityState.background` (#1196: an iOS app's link kept open while it is suspended)
/// 169: envelope `editor.saved` (`EditorSaved`), `EditorBuffer.savedRevision|saveFailure` (optional) (#1204)
/// 170: `editor.saveCopy` (`EditorSaveCopyParams`) -> `.accepted`, error code `fileExists` (#1175)
/// 171: editor selections (#1174): `editor.select` (`EditorSelectParams`) -> `.accepted`, `editor.selection`
///     (`SessionTarget`) -> `editorSelections` (`EditorSelections`, `EditorSelectionInfo`, `EditorLineRange`),
///     `LayoutRevealParams.selection` (optional)
/// 172: `DaemonShutdownParams.holdNewWork`, `DaemonDrain.holdsNewWork` (both optional, missing = holds) (#1248)
/// 173: `VersionMismatch.backgroundTasks` (optional) (#1253)
/// 174: `Welcome.staleExecutable` (optional, only true kept) (#1259)
/// 175: `SessionArchiveParams.children` (`SessionArchiveChildren`), `.forceChildren`, error codes `hasChildren` and
///     `childrenWouldLoseWork`, `ProtocolError.children` (`ArchiveChild`, `ArchiveChildLoss`) (all optional) (#1268)
/// 176: `BrowserMenuItem.copy` (optional): Copy Link's text, copied by the viewer (#1228)
public enum ProtocolVersion {
/// 177: `project.trust` takes `ProjectTrustTarget` (`sessionID` optional); `SetTrustParams.sessionID`,
///      `TrustFileParams.sessionID` (optional): trust judged on a session's workspace (#1271)
/// 178: `simulator.rotate` takes `SimulatorRotateParams` (`direction`, `orientation` optional; `SimulatorOrientation`,
///      `SimulatorRotateDirection`) and answers `simulatorRotated` (`SimulatorRotated`) when it names a turn (#1286)
/// 179: `SlotPool.coresPerBuild`, `.cores` (optional, the `xcode` pool), `host.setSetting` key
///      `xcslot.coresPerBuild` (#1299)
/// 180: `SlotSnapshot.simulators` (`[BootedSimulator]`, optional; `BootedSimulatorReason`), `slots.simulatorSamples`
///      (`SlotSimulatorParams`) -> `slotSimulatorSamples` (`[SlotTimelineSample]`) (#1304, ADR 0044)
/// 181: `SlotSnapshot.simulatorCap` (optional), `slots.simulatorShutdown` (`SlotSimulatorParams`) -> `accepted`,
///      `HostSettings.xcslotSimBootCap|xcslotSimBootCapAuto` (optional) + `HostSettingKey.xcslotSimBootCap` (#1305, ADR 0044)
/// 182: `simulator.keep` (`SimulatorKeepParams`) -> `simulatorKept` (`SimulatorKept`), `slots.simulatorKeep`
///      (`SlotSimulatorKeepParams`) -> `accepted`; `BootedSimulator` reason `kept`, `keptUntil`, `keptBySessionID` filled
///      (#1306, ADR 0044)
/// 183: `slots.simulatorScreenshot` (`SlotSimulatorParams`) -> `slotSimulatorScreenshot` (`SlotSimulatorScreenshot`);
///      `BootedSimulator.keptAt|nextShutdownOverCap` (optional) (#1308, ADR 0044)
/// 184: `SimulatorFrame.screenCornerRadii` (`SimulatorCornerRadii`, optional): corners that differ (#1312)
/// 185: `simulator.services` (`SimulatorServicesParams`) -> `simulatorServices` (`SimulatorServicesState`);
///      `SimulatorDevice.servicesOff` (optional) (#1322, ADR 0045)
/// 186: `project.simulatorServices` (`ProjectSimulatorServicesParams`) -> `simulatorServices`;
///      `SimulatorServicesState.Service.global|shared`, `HostSettings.simulatorServices` (optional); host setting key
///      `simulators.services.<id>` (#1323)
/// 187: `AgentCompactParams.next` (optional), `QueuedPrompt.origin` (`PromptOrigin`) and `.next` (optional) (#1333)
/// 188: `SimulatorDevice.checkout|project` (optional): the owning checkout's directory name and project name (#1319)
/// 189: `SessionOutcome.inferred` (optional): the daemon set the outcome from the checkout, the agent reported none (#1366)
/// 190: `SimulatorUIElement.identifier` (optional): the element's `accessibilityIdentifier` (#1368)
/// 191: `session.runSetup` (`SessionTarget`) -> `session` (#1374, ADR 0047)
/// 192: `SimulatorFrame.buttons` (`[SimulatorFrameButton]`, optional, lossy), `SimulatorButton.volumeUp|volumeDown` (#1371)
/// 193: `SimulatorServicesState.Device.started|startsAtNextBoot` (optional, lossy): services started live (#1363, ADR 0048)
/// 194: `SimulatorServicesParams.requires`, `SimulatorServicesState.features` (`Feature`, optional, lossy),
///      `SimulatorServicesState.Suggestion.feature` (optional): services checked by app feature (#1365)
/// 195: `ProjectSettingKey.setupCommand|setupWait|setupCopy|setupLink|teardownCommand` (`worktrees.setup.*`,
///      `worktrees.teardown.command`) (#1375, ADR 0047)
/// 196: `project.settings` (`ProjectSettingsParams`) -> `project`: an agent's own project's settings (#1382)
/// 197: `terminal.theme` (`TerminalThemeParams`) -> `accepted`; `DiskCheckoutUsage.terminalMemoryBytes` (optional): the
///      daemon's terminal mirrors (#1385, ADR 0049)
/// 198: `TerminalSubscription.snapshot` (optional): a client at 198+ attaches from the mirror's VT snapshot instead of
///      the byte replay and stops answering terminal queries; the daemon answers them (#1386, ADR 0049)
/// 199: `TerminalInfo.program` (optional, lossy): the terminal's foreground program, most specific name first (#1392)
/// 200: `HostSettings.keepAwake` (optional) + `HostSettingKey.keepAwake` (`host.keepAwake`, bool|unset, #714)
/// 201: `Project.remotes` (`[GitRemote]`, optional, lossy, live): the repository's git remotes, matched by `ProjectResolver` (#1411)
/// 202: panels (ADR 0050): `panel.open` (`PanelOpenParams`) -> `panelTab`, `panel.setState` (`PanelSetStateParams`) ->
///      `accepted`, `panel.act` (`PanelActParams`, person only) -> `accepted`, `panel.view` (`PanelTabTarget`) -> `panelView`;
///      the `panel.view` event; `Surface.panel`, `Session.panelTabs` (optional, lossy), the `PanelTree` view tree; error codes
///      `panelNotFound`, `panelUntrusted` (#1416)
/// 203: `panel.trust` (`PanelTrustParams`, person only) -> `accepted`; `PanelView.approval` (`PanelApproval`, optional,
///      lossy): a project panel waiting for approval (#1417)
/// 204: `SessionVisibleParams.panelTabIDs` (optional, malformed nil): the panel tabs a connection shows;
///      `HostSettings.panelRefresh` (`[String: PanelRefreshMode]`, optional, lossy) + host setting key
///      `panels.refresh.<name>` (`backoff|always|paused`|unset) (#1418)
/// 205: `panel.refresh` (`PanelTabTarget`, person only) -> `accepted`; `PanelTab.title|symbol|badge` and
///      `PanelView.folder|problem` (`PanelProblem`) (optional, lossy): what a client draws a panel tab with (#1419)
/// 206: panel form field kind `date` (`PanelInput.time`, optional) and `PanelAction.form` (optional, lossy): a button that
///      opens a form in a sheet instead of running a verb; `PanelAction.action` may then be absent (#1420)
/// 207: panel actions (#1424): `panel.act` answers `panelActed` (`PanelActed`: `PanelClientEffect` copy|show|pickProject,
///      lossy) instead of `accepted`; `PanelActParams.key`, `PanelView.acts` (`PanelActState`), `PanelTree.then`,
///      `PanelConfirm.destructive` (optional, lossy); `PanelUserInput.pick`; error code `panelActionGone`
/// 208: panel terminal, agent and composer verbs (#1425): `PanelClientEffect.insert` (`PanelComposerInsert`), and
///      `TerminalInfo.panelRun` (`PanelRunLink`, optional, lossy): the panel tab and name a `terminal.run` reruns under
/// 209: panel agent tools (#1426): `panel.list` (`PanelListParams`) -> `panels` (`[PanelInfo]`), `panel.check`
///      (`PanelCheckParams`) -> `panelChecked` (`PanelCheckResult`); tool connections may send `panel.list|check|open|view`
/// 210: `SimulatorDevice.sessionName` (optional, lossy): the session owning a Percolator device's checkout, for the picker
/// 211: panel pictures (#1427, ADR 0052): `PanelCheckParams.screenshot` (`PanelPictureRequest`), `PanelCheckResult.picture|
///      pictureProblem`; the `panel.render` envelope (`PanelRender`, daemon -> one Mac app connection) and
///      `panel.render.answer` (`PanelRenderAnswerParams`, person only) -> `accepted`
/// 212: `PanelInfo.props` (optional, lossy): a panel's declared props with their defaults, for the palette's Open... (#1428)
/// 213: Settings > Panels (#1429): `panel.catalog` (`PanelCatalogParams`, person only) -> `panels`; `PanelInfo.shadows|
///      refresh` (`PanelRefreshInfo`)`|lastRun` (`PanelLastRun`)`|approval` and `PanelTrustParams.projectID` (optional,
///      `sessionID` now optional too); `HostSettings.panelEvery|projectPanels` (`PanelOverrides`, optional, lossy) + host
///      setting keys `panels.every.<name>` (int|unset) and `panels.project.<id>.refresh|every.<name>`
/// 214: `SimulatorState.listProblem` (optional, lossy): the daemon's device list failed, `devices` may be stale (#1477)
/// 215: panel capabilities (#1478): `PanelApproval.capabilities`, `PanelInfo.capabilities`, `PanelCheckResult.warnings`,
///      `PanelLastRun.warnings` (optional, lossy)
/// 216: messages into a running turn (#1512): `AgentPromptParams.delivery` (`PromptDelivery` now|afterTurn, optional, lossy),
///      `QueuedPromptTarget.deliver` (optional), `QueuedPrompt.delivered|quickReply`, `UserMessage.midTurn|quickReply`,
///      `Agent.deliversMidTurn` (optional, lossy); agent event `quickReply` (`QuickReply`)
/// 217: `Snapshot.databaseProblem` (`DatabaseProblem`, optional, lossy): why the host's stored projects aren't shown (#1515)
/// 218: panel props (#1486, ADR 0055): `PanelInfo.propFields` (`[PanelProp]`, optional, lossy) and `propValues`
///      (every prop's value in force; `props` = only the asked ones');
///      `HostSettings.panelProps` and `PanelOverrides.props` (optional, lossy) + host setting keys
///      `panels.props.<panel>.<prop>` and `panels.project.<id>.props.<panel>.<prop>`; `HostSettingValue.json`
/// 219: `BrowserMediaAttachParams.stills` (optional); lane frame flag 0x10 + u32 content id, lane tags 7 `still` (a lossless
///      picture of a settled page in chunks) and 8 `stillAck`, sent only on a stream attached with `stills` (#1521)
/// 220: panel toolbar item kind `spacer` (no fields; an older client draws its unknown placeholder) (#1494)
/// 221: panel list rows nest (#1436): `PanelRow.children` (`[PanelRow]`, optional, lossy, <= `PanelRow.maxDepth` levels)
///      and `PanelRow.collapsed` (optional, lossy)
/// 222: per-project values for host and bundled panels (#1516): `PanelOverrides.host` (`HostPanelOverrides`, optional, lossy)
///      + host setting keys `panels.project.<id>.host.refresh|every.<name>` and `panels.project.<id>.host.props.<panel>.<prop>`
/// 223: `simulator.pointer` (`SimulatorPointerParams`, person only) -> `accepted`: mouse input for an iPad simulator's own
///      pointer, offered with the worker capability `pointer` (#1544)
/// 224: Customize a bundled panel (#1430): `panel.customize|compare|resetToBundled` (`PanelBundledParams`) and
///      `panel.keepCustomized` (`PanelKeepCustomizedParams`), all person only; result kind `panelComparison`
///      (`PanelComparison`, `PanelFileChange`); `PanelInfo.customization` and `PanelView.customization` (optional, lossy)
/// 225: an agent's own account, unread mark and outcome (#1454, ADR 0056): `Agent.accountID|unread|outcome` (`unread` always
///      sent; the session-level ones stay on the wire, derived, for older peers), `SetAccountParams.agentID` and
///      `session.markSeen` `SessionSeenParams.agentID` (optional, strict); several equal agents in one session: `agent.create`
///      (`AgentCreateParams`) -> `sessionCreated`, `agent.close` (`AgentCloseParams`; a working agent without `force` is
///      `workRunning`), `agent.reopen` (`AgentTarget`) and `agent.rename` (`AgentRenameParams`) -> `session`, all person only;
///      `Session.closedAgents` (optional, lossy), `Agent.name|title` (optional); who hears what: `Agent.promptedAt|activeAt`,
///      `Session.parentAgentID`, `SpawnPlan.agentID`, `SpawnPlanItem.agentID`, `HostNotification.agentID`,
///      `SessionSendParams.toAgent` (all optional)
    /// 226: `NotificationsSubscribeParams.viewingAgents` (optional, strict), the agents whose tabs a client shows (#1454)
    /// 227: agents adding agents (#1454, ADR 0056): `SpawnWorkspaceKind.session`, `SessionSpawnParams.asAgent` and
    ///      `SpawnPlanDraftItem.asAgent` (optional, strict) ask for an agent in the asking session itself, `SessionCreated.agentID`
    ///      (optional) names it, `Agent.addedBy` (optional) the agent that added it; `SessionDigest.agents` (`AgentDigest`, optional,
    ///      lossy); a tool may send `agent.close` for an agent its own one added, and `session.send` inside its own session
    /// 228: panel settings in the project's config files (#1565, ADR 0058): `project.setPanelSetting` (`SetPanelSettingParams`,
    ///      person only) -> `project`; `ProjectSettings.panels` (`PanelSettingLayers`, `PanelSettings`) and
    ///      `ProjectUserSettings.panels` (optional, lossy). Retired: `HostSettings.projectPanels` is never sent and the
    ///      `panels.project.<id>.…` host setting keys are refused (`invalidRequest`)
    /// 229: a simulator that keeps the host busy (#1573): `BootedSimulator.highCPUSince` (optional, lossy) while it lasts and the
    ///      event `simulator.highCPU` (`SimulatorHighCPU`), once per episode
    /// 230: entitlements turn on simulator services (#1517, ADR 0059): `SimulatorServicesState.Service.entitlement`
    ///      (`Entitlement`, optional, lossy) and its source `entitlement` (an older client reads `builtIn`)
    /// 231: spaces (#1579, ADR 0060): `SidebarLayout.spaces` (`SidebarSpace`, `SpaceIcon`, `SpaceColor`), `space` on a layout's
    ///      project entries and groups, `SidebarOp` `createSpace|editSpace|moveSpace|deleteSpace` and `space` on
    ///      `moveProject|moveGroup|createGroup`, `ProjectAddParams.space` (all optional)
    /// 232: FileContent kind `media` (type, size, version; no bytes); files.readRange reads audio and video of any size (#1572)
    /// 233: a panel's settings where it is used (#1568): `PanelClientEffect.settings` (the panel verb `settings.open`), and
    ///      `panel.list` fills `PanelInfo.refresh`
    /// 234: details on board cards (#1566): `PanelTile.detail` and `PanelTile.lazyDetail` (optional, lossy), as a row's; a lazy
    ///      one asks with the same `panel.act` `detail`, its `row` the card's id; `PanelUserInput.reloadDetail`
    /// 235: the merge queue (#1591, ADR 0061): `mergeQueue.submit|status` (tool only), `mergeQueue.remove|pause|resume|log|
    ///      answerConsent|forgetConsent|setArchiveWhenLanded`; result kinds `mergeQueueTicket`, `mergeQueueLog`; the event
    ///      `mergeQueue.updated` and `Snapshot.mergeQueues` (`ProjectMergeQueue`); `SessionArchiveParams.removeFromQueue`, error
    ///      `sessionQueued`; `ProjectSettingKey.mergeQueueVerify|mergeQueueLanded`; `NotificationKind.mergeQueue*`
    /// 236: the merge queue's commands from the target branch (#1600, ADR 0063): `ProjectMergeQueue.shared` (`MergeQueueCommands`,
    ///      optional, lossy), `landed` on `MergeQueueConsent`, `MergeQueueConsentRequest` and `MergeQueueConsentAnswerParams`
    ///      (optional; an answer without the request's is refused)
    /// 237: the project folder after a landing (#1605, ADR 0063): `mergeQueue.updateFolder` (person only),
    ///      `ProjectMergeQueue.folder` (`ProjectFolderStatus`, optional, lossy), `MergeQueueCommands.updatesProjectFolder`
    ///      (optional); `ProjectSettingKey.mergeQueueUpdatesFolder` (`.bool`)
    /// 238: prop choices a panel's program supplies (#1569): `PanelProp.choices` (`PanelPropChoices`, optional, lossy);
    ///      `panel.choices` (`PanelChoicesParams`, person only) -> `panelChoices` (`PanelChoices`); `PanelCheckResult.options`
    ///      (optional, lossy) for a check with a `choices` event
    /// 239: how work lands (#1598, ADR 0065): `ProjectSettingKey.landingMethod|landingWhen` (`.string`), `LandingMethod`,
    ///      `MergeQueueConsentRequest.asksMethod`, `method` and `shares` on `MergeQueueConsentAnswerParams`, `method` and `when` on
    ///      `MergeQueueCommands` (all optional), the landing failure kind `method` (an older client reads `unknown`)
    /// 240: the merge queue's jobs in the build queue (#1609): `mergeQueue` (`SlotMergeQueueCheck`, optional, lossy) on
    ///      `SlotJob`, `SlotTimelineMeta` and `SlotTimelineSummary`
    /// 241: what a landing does and did (#1607): `LandingSummary` on `MergeQueueLog.summary` and `AgentNotice.landing` (both
    ///      optional, tolerant)
    /// 242: the turn a window starts inside (#1610): `ConversationSnapshot.cutTurn` and `AgentHistoryPage.cutTurn`
    ///      (`CutTurn`, optional, malformed reads nil)
    /// 243: simulators muted while a test run holds them (#1612): `simulator.setSound` (`SimulatorSoundParams`, person only),
    ///      `SimulatorDeviceState.sound` (`SimulatorSound`, optional), `simulators.muteDuringTests` as `ProjectSettingKey` (git only),
    ///      `HostSettingKey` and `HostSettings.simulatorsMuteDuringTests` (optional)
    /// 244: a failed build whose failed tests run again (#1615): `rerun` (`SlotRerun`) and `rerunOf` on `LandingSummary.Build` and
    ///      `SlotTimelineSummary` (all optional, tolerant); its state stays `failed`
    /// 245: sessions remember their work item (#1616, ADR 0066): `Session.workItem` and `SessionCreateParams.workItem`
    ///      (`WorkItem`, optional, malformed reads nil)
    /// 246: an added agent's name (#1621): `SessionSpawnParams.name` (optional, malformed reads nil)
    /// 247: emoji icons and one palette (#1583): the kind `emoji` on `SpaceIcon`, `ProjectIcon` and `ResolvedProjectIcon` (an
    ///      older app draws the letter or its default icon), `SpaceColor` also `#RRGGBB` (an older app reads gray)
    /// 248: the prompt New Session on an issue starts with (#1617): `sessions.issuePrompt` as `ProjectSettingKey` (git only) and
    ///      `HostSettingKey`, `HostSettings.issuePrompt` (optional)
    /// 249: each project's workspace (#1634, ADR 0067): `Project.workspaceSessionID` (optional, malformed reads nil),
    ///      `project.openWorkspace` (`ProjectTarget`, person only) -> `session`
    /// 250: notes on page elements (#1644, ADR 0069): `browser.notes.lookup|list|add|edit|remove|clear|setAgent|send` (person
    ///      only, results `browserNoteFound|browserNotes|browserNote`), the event `browser.notes` (session topic),
    ///      `BrowserTab.openedBy|notesAgent|noteCount`, `UserMessage.notes` and `QueuedPrompt.notes` (`PromptNotes`), all
    ///      optional, malformed reads nil (an older app shows the message's text)
    /// 251: a panel tree's `stale` (#1655): what the program printed is old, so the daemon runs it once more at once. Optional,
    ///      malformed reads nil; only `panel.check` answers carry it (the daemon drops it from a tab's view)
    /// 252: notes on an app's controls in a simulator tab (#1648, ADR 0069): `simulator.notes.list|add|edit|remove|clear|setAgent|send`
    ///      (person only, results `simulatorNotes|simulatorNote`), the event `simulator.notes` (session topic), the note target
    ///      `control` (`AppControl`; an older app shows the note's text), `PromptNote.screen`, `SimulatorUITree.app`,
    ///      `SimulatorTab.openedBy|notesAgent|noteCount`, all optional, malformed reads nil
    /// 253: Markdown in a panel's detail (#1659): `PanelDetail.markdown` (optional, malformed reads nil; an older app shows the
    ///      source); `PanelUserInput.link` (`url`, person only), a click on one of its links
    /// 254: hidden browser tabs sleep (#1666, ADR 0070): `BrowserTab.asleep` (live) and `keepAwake`, both optional,
    ///      `browser.setKeepAwake` -> `accepted`, `browser.sleepPicture` -> `browserSleepPicture` (both person only),
    ///      `browser.sleepTabs` as `HostSettingKey` and `HostSettings.browserSleepTabs` (optional)
    /// 255: sections in a panel's detail (#1661): `PanelDetail.sections` (`PanelDetailSection` of `PanelDetailEntry`), optional,
    ///      malformed reads nil (an older app shows the detail without them)
    /// 256: the memory limit of sleeping browser tabs (#1675): `browser.memoryLimitGB` as `HostSettingKey`,
    ///      `HostSettings.browserMemoryLimitGB` and `browserMemoryLimitAutoGB` (optional)
    /// 257: find in a browser tab's page: `browser.find` (`BrowserFindParams`) -> `browserFound` (`BrowserFound`), person only;
    ///      `BrowserTabTarget.ignoringCache` (optional; `browser.reload` only: an older daemon reloads from its cache)
    /// 258: the agent driving a browser tab (#1679): `BrowserTab.driver` (`BrowserDriver`, live), optional, malformed reads nil
    /// 259: remote images in a panel's detail (#1663, ADR 0071): `panel.image` (`PanelImageParams`) -> `panelImage` (`PanelImage`),
    ///      `panel.setImageHost` (`PanelImageHostParams`) -> `accepted`, both person only; `PanelView.imageHosts` and
    ///      `PanelInfo.imageHosts` (optional, malformed reads nil; nil = an older daemon: images stay links)
    /// 260: filter menus in a panel's toolbar (#1656): toolbar item kind `menu` (`PanelToolbarMenu`; an older client draws its
    ///      unknown placeholder), `PanelChoice.prominent` and `default`, `PanelToggle.default`, `PanelOption.section` and
    ///      `shortTitle`, all optional
    /// 261: the person holds a browser tab (#1680): `BrowserTab.held` (optional, persisted), `browser.setHeld` -> `accepted`
    ///      (person only), `BrowserCdpParams.reads` (optional), the error `browserHeld`
    /// 262: remote browser pages in full colour (#1528): `SimulatorCodec.hevc444` (3) in `BrowserMediaAttachParams.codecs` and a
    ///      lane `config`, sent only to viewers that list it (an older daemon drops it from the list)
    /// 263: the agent's cursor on a browser page (#1682): `BrowserCdpParams.pointer` (`BrowserAgentPointer`, optional, malformed
    ///      reads nil) and the event `browser.agentPointer` (`BrowserAgentPointerEvent`; an older client skips it)
    /// 264: the tab a panel click opened (#1695): `PanelActed.openedTab` (`Surface`), optional, malformed reads nil
    /// 265: tables in panels (#1567): node kind `table` (`PanelTable`; an older client draws its unknown placeholder),
    ///      `PanelRow.cells`, `PanelTab.tables` (persisted, malformed entries dropped), both optional, and `panel.setColumns`
    ///      (`PanelSetColumnsParams`) -> `accepted`, person only
    /// 266: tool results on demand (#1704): `ToolResult.leftOut` (optional, only true kept) marks a larger result a snapshot or
    ///      history page left out, sent only to peers that know it; `agent.toolResults` (`AgentToolResultsParams`) ->
    ///      `toolResults` (`AgentToolResults`)
    /// 267: the two-finger history swipe under way on a page (#1711): `BrowserViewerKind.swipe` (`browser.viewer` kind `swipe`:
    ///      `BrowserSwipe`; an older client skips it)
    /// 268: Percolator's section in an issue page (#1707, ADR 0073): the event `browser.sectionAction` (`BrowserSectionAction`,
    ///      only to the connection that clicked; an older client skips it), `browser.issueSection` as `HostSettingKey` and
    ///      `HostSettings.browserIssueSection` (optional)
    /// 269: where a new project goes (#1725): `HostBrowseParams.space` (optional, malformed reads nil) and
    ///      `host.checkDestination` (`HostDestinationParams`) -> `hostDestination` (`HostDestination`), person only
    /// 270: a project's cleanup rules (#1730): `ProjectSettingKey.disposable` (`disk.disposable`) and the `ProjectSettingValue` it
    ///      holds, a list of `DisposableRule` (an older client skips the key)
    /// 271: what to warn about before a folder becomes a project (#544): `FolderRisk` as the optional `risk` of
    ///      `HostDirectory`, `HostEntry`, `HostRepository` and `HostDestination` (an unknown value reads `unknown`)
    /// 272: setting a project up with an agent (#1383): `Project.setup` (`ProjectSetup`), `ProjectSettings.isConfigured`,
    ///      `project.setUp` (`ProjectTarget`) -> `sessionCreated`, `project.dismissSetup` (`ProjectTarget`) -> `project`, both
    ///      person only, and the tool-only `project.testSetup` (`SessionTarget`) -> `projectSetupTest` (`ProjectSetupTest`)
    /// 273: what cleanup rules match but never delete (#1734): `disk.skipped` (`DiskSkippedParams`) -> `diskSkipped` (`DiskSkipped`);
    ///      tools for their own session's project
    /// 274: where a project's name and icon come from (#1729): `Project.detected` (`ProjectDetection`, optional, malformed reads
    ///      nil; before, only in the project row) and `project.resetName` (`ProjectTarget`) -> `project`, person only
    /// 275: cloning into a project (#1726): `project.clone` (`ProjectCloneParams`) -> `projectClone` (`ProjectClone`),
    ///      `project.cancelClone` (`ProjectCloneTarget`), event `project.clones`, `Snapshot.projectClones` (omitted when
    ///      empty), `DaemonDrain.clones` (optional)
    /// 276: a setup that fails or is out of date (#1731): `ProjectSetup.change`, `.dismissedChange`, `.failure` and `.missing` (all
    ///      optional), `project.dismissSetupChange` (`DismissSetupChangeParams`) -> `project`, person only, and the tool-only
    ///      `project.recordSetup` (`RecordSetupParams`) -> `accepted`
    /// 277: creating a project (#368): `project.create` (`ProjectCreateParams`) -> `project`, person only, and the error code
    ///      `gitIdentityMissing`
    /// 278: the repositories in a folder that isn't one (#1727): `host.repositories` (`HostRepositoriesParams`) ->
    ///      `hostRepositories` (`HostRepositories`), person only
    /// 279: agents ask for projects (#1732, ADR 0078): `Session.projectRequests` (`ProjectRequest`, omitted when none),
    ///      `session.requestProject` (`ProjectRequestParams`, tools only) -> `projectRequested` (`ProjectRequested`) and
    ///      `session.answerProjectRequest` (`ProjectRequestAnswerParams`) -> `accepted`, person only
    /// 280: the repositories used with an agent that aren't projects yet (#1728): `host.usedRepositories`
    ///      (`HostUsedRepositoriesParams`) -> `hostUsedRepositories` (`HostUsedRepositories`), person only
    public static let current = 280
    /// The first version whose daemon lists the repositories used with an agent (#1728).
    public static let hostUsedRepositories = 280
    /// The first version whose agents ask for projects (#1732).
    public static let projectRequests = 279
    /// The first version whose daemon lists the repositories in a folder (#1727).
    public static let hostRepositories = 278
    /// The first version whose daemon creates projects (#368).
    public static let projectCreate = 277
    /// The first version whose daemon says when a project's setup fails or may be out of date (#1731).
    public static let setupChanges = 276
    /// The first version whose daemon clones (#1726).
    public static let projectClone = 275
    /// The first version whose projects say where their name and icon come from, and can go back to them (#1729).
    public static let projectIdentity = 274
    /// The first version whose daemon keeps what a project needs from its cleanup rules, and says what (#1734).
    public static let diskSkipped = 273
    /// The first version whose daemon sets a project up with an agent (#1383).
    public static let projectSetup = 272
    /// The first version whose daemon checks a new project's destination (#1725).
    public static let projectDestination = 269
    /// The first version whose panel tabs keep a table's columns.
    public static let panelTables = 265
    /// The first version whose clients take left-out tool results and ask for them (#1704).
    public static let toolResultsOnDemand = 266
    /// The first version whose browser tabs can be held.
    public static let browserHold = 261
    /// The first version whose panel details show remote images (#1663).
    public static let panelImages = 259
    /// The first version that finds text in a browser tab's page.
    public static let browserFind = 257
    /// The first version whose hidden browser tabs sleep (#1666).
    public static let browserSleep = 254
    /// The first version whose simulator tabs take notes (#1648).
    public static let simulatorNotes = 252
    /// The first version whose browser tabs take notes (#1644).
    public static let pageNotes = 250
    /// The first version whose projects have a workspace (#1634, ADR 0067).
    public static let projectWorkspaces = 249
    /// The first version whose daemon keeps an emoji icon and any space colour (#1583).
    public static let emojiIcons = 247
    /// The first version whose projects say how their work lands (#1598, ADR 0065).
    public static let landing = 239
    /// The first version whose daemon has a merge queue (#1591).
    public static let mergeQueue = 235
    /// The first version whose sidebar layout has spaces (#1579, ADR 0060).
    public static let spaces = 231
    /// The first version whose daemon takes `PanelUserInput.reloadDetail` (#1566).
    public static let panelDetailReload = 234
    /// The first version whose Mac app draws `panel.render` (#1427, ADR 0052).
    public static let panelRender = 211
    /// The first version whose daemon keeps a project's panel settings in the project's config files (#1565, ADR 0058).
    public static let projectPanelSettings = 228
    /// The first version whose `panel.list` carries what a panel's settings sheet shows (#1568).
    public static let panelSettingsSheet = 233
    /// The first version whose agents carry their own account, unread mark and outcome (#1454): before it they are the session's.
    public static let agentOwnState = 225
    /// The first version whose clients get a VT snapshot on attach and leave every terminal query to the daemon (#1386).
    public static let terminalSnapshot = 198
    /// The oldest peer `current` this build accepts. Frozen for the first public release (#1166): a literal, never
    /// `current`; it rises only deliberately, to a version the other app shipped at least 90 days ago (ADR 0036,
    /// `scripts/release.sh`), with a `ProtocolFloorGoldens` set frozen for the new floor.
    public static let minimumPeer = 171
    /// This build's window.
    public static let window = ProtocolWindow(current: current, minimumPeer: minimumPeer)

    /// The window of a build speaking `version`: this build's at `current`, else that version only (a test stand-in or a
    /// `PERCOLATOR_PROTOCOL_VERSION_OVERRIDE` daemon, which must refuse every other version).
    public static func window(speaking version: Int) -> ProtocolWindow {
        version == current ? window : ProtocolWindow(current: version, minimumPeer: version)
    }
}
