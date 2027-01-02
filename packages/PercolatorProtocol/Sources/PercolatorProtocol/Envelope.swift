// swiftlint:disable file_length - the Request/Response/Event wire coding is one exhaustive table per direction
import Foundation

// swiftlint:disable:next type_body_length - one case per request method, each with its wire note
public enum Request: Sendable, Equatable {
    case hello(Hello)
    case projectAdd(ProjectAddParams)
    /// Added in 42 (#208). Result: .hostDirectory.
    case hostBrowse(HostBrowseParams)
    /// Person only. Added in 269 (#1725). Result: .hostDestination.
    case hostCheckDestination(HostDestinationParams)
    /// Person only. Added in 278 (#1727). Result: .hostRepositories.
    case hostRepositories(HostRepositoriesParams)
    /// Person only. Added in 280 (#1728). Result: .hostUsedRepositories.
    case hostUsedRepositories(HostUsedRepositoriesParams)
    /// Person only. Added in 275 (#1726). Results: .projectClone as it starts, .accepted.
    case projectClone(ProjectCloneParams)
    case projectCancelClone(ProjectCloneTarget)
    /// Person only. Added in 277 (#368). Result: .project.
    case projectCreate(ProjectCreateParams)
    case projectTrust(ProjectTrustTarget)
    case projectSetTrust(SetTrustParams)
    /// One Claude project file a trust review lists, now and as approved. Result: .trustFile. Added in 115 (#744).
    case projectTrustFile(TrustFileParams)
    /// Added in 49 (#248). Result: .project.
    case projectUpdateSetting(UpdateProjectSettingParams)
    /// Person only (ADR 0058, #1565).
    case projectSetPanelSetting(SetPanelSettingParams)
    case projectRename(ProjectRenameParams)
    /// Back to the name read from the project's files, which are read again. Person only. Added in 274 (#1729). Result: `.project`.
    case projectResetName(ProjectTarget)
    /// The project's workspace, made without an agent when it has none (ADR 0067); idempotent. Person only. Result: `.session`.
    /// Added in 249 (#1634).
    case projectOpenWorkspace(ProjectTarget)
    /// Opens the project's setup chat (#1383); the one already open is answered as it is. Person only. Added in 272.
    case projectSetUp(ProjectTarget)
    /// Hides the Overview's setup card on every device. Person only. Added in 272.
    case projectDismissSetup(ProjectTarget)
    /// Hides the Overview's "may be out of date" card for that change only, on every device; `.project`. Person only. Added in 276 (#1731).
    case projectDismissSetupChange(DismissSetupChangeParams)
    /// `project.iconImage`: the bytes of the project's resolved icon image; answered with `.projectIconImage`. Added in 52 (#133).
    case projectIconImage(ProjectIconImageParams)
    /// `project.importIcon`: store an image in the repo as the project's icon file; answered with `.projectIconImported`. Added in 52 (#133).
    case projectImportIcon(ImportProjectIconParams)
    /// `project.iconCandidates`: images in the project that could be its icon; answered with `.projectIconCandidates`. Added in 52 (#133).
    case projectIconCandidates(ProjectIconCandidatesParams)
    /// `project.emptyWorktreePool`: trashes every free slot of the project's worktree pool (held ones stay); answered
    /// `.worktreePool` with the counts after. Added in 103 (#750).
    case projectEmptyWorktreePool(ProjectTarget)
    /// `disk.usage`: the project's disk use (cached, or a background scan); answered `.diskUsage`. Added in 109 (#804).
    case diskUsage(DiskUsageParams)
    /// `disk.skipped`: what the project's cleanup rules match but never delete; answered `.diskSkipped`. Added in 273 (#1734).
    case diskSkipped(DiskSkippedParams)
    /// `disk.reclaim`: dry-run candidates or deletion of chosen items; answered `.diskReclaim`. Added in 109 (#804).
    case diskReclaim(DiskReclaimParams)
    /// `project.remove`: answered with `.projectRemoved`. Added in 42 (#242).
    case projectRemove(ProjectRemoveParams)
    /// `sidebar.apply`: an atomic batch of sidebar ops; answered with `.sidebarLayout`. Added in 66 (#304).
    case sidebarApply(SidebarApplyParams)
    case sessionCreate(SessionCreateParams)
    /// `session.fork`: answered with `.sessionCreated`. Added in 50 (#147).
    case sessionFork(SessionForkParams)
    case sessionPreviewWorkspace(SessionPreviewParams)
    case sessionArchive(SessionArchiveParams)
    /// Added in 39 (#216). Result: `.session`.
    case sessionUnarchive(SessionTarget)
    /// `session.rename`: change the name and/or worktree branch; answered with `.session`. Added in 37.
    case sessionRename(SessionRenameParams)
    /// `session.report`: the session's own agent reports done/blocked/failed; answered with `.session`. Added in 122 (#698).
    case sessionReport(SessionReportParams)
    /// `session.spawn`: a tool's agent asks for a child session -> `.sessionCreated` (an approved plan item or the `allow` policy covers it) or `.spawnPending` (152). Tool only. Added in 123 (#699).
    case sessionSpawn(SessionSpawnParams)
    /// `session.plan`: a tool's agent declares the sessions it will start -> `.spawnPlan`. Tool only. Added in 152 (#1069).
    case sessionPlan(SessionPlanParams)
    /// `session.plan.answer`: the person allows or denies a session's pending plan -> `.accepted`. Person-only. Added in 152 (#1069).
    case sessionPlanAnswer(SpawnPlanAnswerParams)
    /// `session.requestProject`: a tool's agent asks the person to add, clone or create a project (ADR 0078) -> `.projectRequested`. Tool only. Added in 279 (#1732).
    case sessionRequestProject(ProjectRequestParams)
    /// Person only. Added in 279 (#1732). Result: .accepted.
    case sessionAnswerProjectRequest(ProjectRequestAnswerParams)
    /// `session.revokePlan`: ends the session's plan (pending or approved) -> `.session`. Person-only. Added in 152 (#1069).
    case sessionRevokePlan(SessionTarget)
    /// `session.detach`: the person detaches a child session from its parent -> `.session` (the child, `parentID` nil). Person-only. Added in 124 (#704).
    case sessionDetach(SessionTarget)
    /// `session.stop`: interrupts the turn of every agent in a session -> `.session`. A tool may stop only its own attached children. Added in 127 (#702).
    case sessionStop(SessionTarget)
    /// `session.list`: a tool's agent lists every live session on the host -> `.sessionDigests`. Tool only. Added in 126 (#701).
    case sessionList(SessionListParams)
    /// `session.send`: a tool's agent messages another live session on the host -> `.sessionSent`. Tool only. Added in 126 (#701).
    case sessionSend(SessionSendParams)
    /// `session.heldMessage.answer`: shim (ADR 0062), always `notFound`: nothing is held any more. Person-only. Added in 126 (#701).
    case heldMessageAnswer(HeldMessageAnswerParams)
    /// The merge queue (235, #1591, ADR 0061). `submit` and `status` are tool only -> `.mergeQueueTicket`; `remove` too, also
    /// the person's. `pause`, `resume`, `answerConsent`, `forgetConsent` and `setArchiveWhenLanded` -> `.accepted`; all but
    /// `pause` person only. `updateFolder` (237, #1605), person only: `.accepted` once the project folder is up to date.
    case mergeQueueSubmit(MergeQueueSubmitParams)
    case mergeQueueStatus(SessionTarget)
    case mergeQueueRemove(MergeQueueRemoveParams)
    case mergeQueuePause(ProjectTarget)
    case mergeQueueResume(ProjectTarget)
    case mergeQueueLog(MergeQueueLogParams)
    case mergeQueueAnswerConsent(MergeQueueConsentAnswerParams)
    /// Takes the approval back: what waits is held for a new answer.
    case mergeQueueForgetConsent(ProjectTarget)
    case mergeQueueSetArchiveWhenLanded(MergeQueueArchiveParams)
    case mergeQueueUpdateFolder(MergeQueueUpdateFolderParams)
    /// `project.branches`: the project's local branches; answered with `.branches`. Added in 37.
    case projectBranches(ProjectBranchesParams)
    /// `link.preview`: resolve a URL to a preview card; answered with `.linkPreview`. Added in 43 (#228).
    case linkPreview(LinkPreviewParams)
    case layoutApply(LayoutApplyParams)
    /// `layout.reveal`: show one open tab (un-collapsing its region) and push `layout.revealed`; answered `.session`. Added in 81 (#67).
    case layoutReveal(LayoutRevealParams)
    case sessionMarkSeen(SessionSeenParams)
    /// `session.runSetup`: a worktree session's `worktrees.setup` again (copy, link, a new Setup terminal); answered `.session`.
    /// Added in 191 (#1374, ADR 0047).
    case sessionRunSetup(SessionTarget)
    /// `session.visible`: replaces the sessions this connection shows (their git summaries refresh first); answered
    /// `.accepted`. Added in 102 (#728).
    case sessionVisible(SessionVisibleParams)
    /// `browser.open`: open (or reuse) a browser tab in a session; answered `.browserTab`. Added in 46 (#255).
    case browserOpen(BrowserOpenParams)
    /// `browser.setAppearance`: set or clear (nil = follow the system) the tab page's light/dark override; answered `.accepted`. Added in 82.
    case browserSetAppearance(BrowserSetAppearanceParams)
    /// `browser.setKeepAwake`: keeps the tab from sleeping, or lets it (#1666); `.accepted`. Person only. Added in 254.
    case browserSetKeepAwake(BrowserSetKeepAwakeParams)
    /// `browser.sleepPicture`: the last view of a sleeping tab (#1666): `.browserSleepPicture`. Never wakes it. Person only.
    /// Added in 254.
    case browserSleepPicture(BrowserTabTarget)
    /// `browser.find`: text in the tab's page: `.browserFound`. Person only.
    case browserFind(BrowserFindParams)
    /// `browser.setHeld`: the person takes the tab from agents, or hands it back (#1680); `.accepted`. Person only. Added in 261.
    case browserSetHeld(BrowserSetHeldParams)
    /// The page element a query names, for a note (#1644): `.browserNoteFound`. Never takes the tab over from an agent.
    case browserNotesLookup(BrowserNoteLookupParams)
    /// The tab's unsent notes: `.browserNotes`; changes arrive as the event `browser.notes`.
    case browserNotesList(BrowserTabTarget)
    /// Adds a note with a picture of the view: `.browserNote`.
    case browserNotesAdd(BrowserNoteAddParams)
    case browserNotesEdit(BrowserNoteEditParams)
    case browserNotesRemove(BrowserNoteTarget)
    case browserNotesClear(BrowserTabTarget)
    case browserNotesSetAgent(BrowserNoteAgentParams)
    /// Sends the notes as one prompt; `.accepted` once the agent or its queue has it. A failure keeps every note.
    case browserNotesSend(BrowserNoteSendParams)
    /// Browser host tab requests (#319), added in 69. Each names its tab; `browser.geometry` answers `.browserViewport`,
    /// the rest `.accepted`. Gated like `simulator.*` (remote: the tab's session topic).
    case browserNavigate(BrowserNavigateParams)
    case browserBack(BrowserTabTarget)
    case browserForward(BrowserTabTarget)
    case browserReload(BrowserTabTarget)
    case browserGeometry(BrowserGeometryParams)
    case browserInput(BrowserInputParams)
    case browserZoom(BrowserZoomParams)
    /// A person takes the tab over from an agent (its next call fails `browserTaken`).
    case browserControl(BrowserTabTarget)
    /// A local viewer shows / stops showing a tab: the page's native UI comes to it (#344, 72). Local, non-tool only.
    case browserViewerAttach(BrowserViewerAttachParams)
    /// The viewer's answer to a native request (#344, 72). Local, non-tool only.
    case browserNativeAnswer(BrowserNativeAnswerParams)
    /// A viewer takes a tab as a video stream / lets it go (#317, 74). Answer `.browserMedia` / `.accepted`.
    case browserMediaAttach(BrowserMediaAttachParams)
    case browserMediaDetach(BrowserMediaDetachParams)
    /// `browser.cdp`: one CDP call of an agent's browser tool (#318, 76); answers `.browserCdp`. Tool connections only.
    case browserCdp(BrowserCdpParams)
    /// Per-project browser site approval (#321, 77): `browserSites.list` answers `.browserSiteGrants`, the rest `.accepted`.
    case browserSitesList(BrowserSitesProject)
    case browserSitesRevoke(BrowserSitesRevokeParams)
    case browserSitesAnswer(BrowserSitesAnswerParams)
    case browserSitesClear(BrowserSitesClearParams)
    /// The person's answer to a `person.approval` -> `.accepted`. Person-only, never approvable. Added in 87 (#488, ADR 0005).
    case personApprovalAnswer(PersonApprovalAnswerParams)
    /// The person's DevTools inspector of a tab (#416, 83): open (idempotent) / close, `.accepted`; the state rides
    /// `BrowserTab.inspector`. Person-only (tool scope refused).
    case browserInspectorOpen(BrowserTabTarget)
    case browserInspectorClose(BrowserTabTarget)
    case agentPrompt(AgentPromptParams)
    case agentInterrupt(AgentTarget)
    case agentRespond(AgentRespondParams)
    case agentSubscribe(AgentTarget)
    case agentUnsubscribe(AgentTarget)
    case agentHistory(AgentHistoryParams)
    /// `agent.toolResults`: results a snapshot or page left out: `.toolResults`.
    case agentToolResults(AgentToolResultsParams)
    /// Full-text search over the stored conversations (#870).
    case historySearch(HistorySearchParams)
    /// A page of one stored conversation as text excerpts (#1150, ADR 0037). Added in 164.
    case historyRead(HistoryReadParams)
    /// `agent.clear`: the agent starts a fresh Claude session in the same tab; answered with `.agent`. Added in 30.
    case agentClear(AgentTarget)
    /// Adds an agent to a session and sends it its first prompt; answered with `sessionCreated`. Added in 225 (#1454).
    case agentCreate(AgentCreateParams)
    /// Closes an agent and its tabs, keeping its record in `Session.closedAgents`; answered with `session`. Added in 225.
    case agentClose(AgentCloseParams)
    /// Brings a closed agent back with its tab, its queue paused; answered with `session`. Added in 225.
    case agentReopen(AgentTarget)
    /// Names an agent; answered with `session`. Added in 225.
    case agentRename(AgentRenameParams)
    /// `agent.setProvider`: move an agent that has no conversation to another provider; answered with `.agent`. Added in 85
    /// (#457).
    case agentSetProvider(AgentSetProviderParams)
    /// `agent.compact`: queue a compaction of the agent's conversation behind its running turn (then a "continue" prompt);
    /// answered with `.agentCompact`. Added in 119 (#905).
    case agentCompact(AgentCompactParams)
    /// `agent.queueSendNow`: send a queued prompt now, interrupting the running turn. Added in 33.
    case agentQueueSendNow(QueuedPromptTarget)
    /// `agent.queueCancel`: drop a queued prompt. Added in 33.
    case agentQueueCancel(QueuedPromptTarget)
    /// `agent.queueTake`: remove a queued prompt and return its text (`.queueTaken`). Added in 33.
    case agentQueueTake(QueuedPromptTarget)
    /// `attachment.begin`: start an upload into an agent's store; answered `.attachmentUpload`. Added in 53 (#130).
    case attachmentBegin(AttachmentBeginParams)
    /// `attachment.finish`: all bytes sent; answered `.attachment`. Added in 53 (#130).
    case attachmentFinish(AttachmentUploadTarget)
    /// `attachment.cancel`: drop an upload; answered `.accepted`. Added in 53 (#130).
    case attachmentCancel(AttachmentUploadTarget)
    /// `attachment.read`: a stored attachment's bytes; answered `.attachmentData`. Added in 53 (#130).
    case attachmentRead(AttachmentReadParams)
    /// `attachment.derive`: a stored image resized to a preset, stored beside it; answered `.attachment`. Added in 82 (#271).
    case attachmentDerive(AttachmentDeriveParams)
    /// `attachment.movePending`: rename a pending core agent's store dir to another project; answered `.accepted`. Added in 120 (#907).
    case attachmentMovePending(AttachmentMovePendingParams)
    /// `attachment.discardPending`: remove a pending core agent's store dir; answered `.accepted`. Added in 120 (#907).
    case attachmentDiscardPending(AttachmentDiscardPendingParams)
    case taskOutput(TaskOutputParams)
    case taskStop(TaskStopParams)
    case terminalOpen(TerminalOpenParams)
    case terminalClose(TerminalTarget)
    case terminalRestart(TerminalRestartParams)
    case terminalResize(TerminalResizeParams)
    /// `terminal.theme`: the appearance a client shows a session's terminals in, for the daemon's answers to programs;
    /// answers `.accepted`. Person only. Added in 197 (#1385).
    case terminalTheme(TerminalThemeParams)
    case terminalSubscribe(TerminalSubscribeParams)
    case terminalUnsubscribe(TerminalTarget)
    /// `scope` added in 166 (#1154).
    case diffSubscribe(DiffSubscribeParams)
    case diffUnsubscribe(DiffSubscribeParams)
    case diffFile(DiffFileParams)
    /// One side of a changed file, size and bytes. Added in 165 (#1153). Result: .diffBlob.
    case diffBlob(DiffBlobParams)
    /// One listed commit's changes. Added in 166 (#1154). Result: .diffSummary.
    case diffCommit(DiffCommitParams)
    /// Added in 48 (#226). Result: .fileListing.
    case filesList(FilePathParams)
    /// Added in 48 (#226). Result: .fileContent.
    case filesRead(FilePathParams)
    /// Added in 48 (#226). Result: .fileSearch.
    case filesSearch(FileSearchParams)
    /// Added in 48 (#226). Result: .accepted, then `files` envelopes until `files.unsubscribe`.
    case filesSubscribe(SessionTarget)
    /// Added in 48 (#226). Result: .accepted.
    case filesUnsubscribe(SessionTarget)
    /// Added in 86 (#474). Result: .fileChunk.
    case filesReadRange(FileRangeParams)
    /// Added in 86 (#474). Result: .accepted, then `file` envelopes for that path until `files.unwatch`.
    case filesWatch(FilePathParams)
    /// Added in 86 (#474). Result: .accepted.
    case filesUnwatch(FilePathParams)
    /// A file's editor buffer (ADR 0038). Added in 167 (#1168). Result: .editorOpened.
    case editorOpen(EditorOpenParams)
    /// Added in 167 (#1168). Result: .editorEdited.
    case editorEdit(EditorEditParams)
    /// Added in 167 (#1168). Result: .accepted.
    case editorClose(EditorBufferTarget)
    /// Added in 170 (#1175). Result: .accepted.
    case editorSaveCopy(EditorSaveCopyParams)
    /// This connection's caret/selection in a buffer it holds. Added in 171 (#1174). Result: .accepted.
    case editorSelect(EditorSelectParams)
    /// The session's editor selections, newest first (tools may ask). Added in 171 (#1174). Result: .editorSelections.
    case editorSelection(SessionTarget)
    /// A file preview tab (ADR 0004): the session's tab already on that file, else a new one. Added in 88 (#475). Result: .previewTab.
    case previewOpen(PreviewOpenParams)
    /// Panel tabs (ADR 0050), added in 202 (#1416). `panel.open` answers `.panelTab` (a new tab of the panel, or the
    /// session's tab already on that panel with the same props); `panel.view` answers `.panelView`; `panel.setState` answers
    /// `.accepted`; `panel.act` answers `.panelActed` (207, #1424; `.accepted` before) once the click's work is done.
    /// `panel.act` is person only, like every request tools aren't allowed.
    case panelOpen(PanelOpenParams)
    case panelSetState(PanelSetStateParams)
    case panelAct(PanelActParams)
    case panelView(PanelTabTarget)
    /// The person approves a project panel's folder at the hash its view showed. Person only. Added in 203 (#1417).
    /// Result: .accepted.
    case panelTrust(PanelTrustParams)
    /// `panel.refresh` (204, #1419): rerun the tab now (the panel menu's Refresh, the error banner's Retry); answers
    /// `.accepted`, then `panel.view` events. Person only.
    case panelRefresh(PanelTabTarget)
    /// `panel.list` (209, #1426): the panels the session can open. Result: .panels.
    case panelList(PanelListParams)
    /// `panel.catalog` (213, #1429): the panels one scope of the host defines, for Settings. Result: .panels.
    case panelCatalog(PanelCatalogParams)
    /// `panel.customize` (224, #1430): copies a bundled panel to the host. Person only. Result: .panels (the copy).
    case panelCustomize(PanelBundledParams)
    /// `panel.compare` (224, #1430): what changed in the bundled panel since its copy. Person only. Result: .panelComparison.
    case panelCompare(PanelBundledParams)
    /// `panel.keepCustomized` (224, #1430): the bundled change was seen, the copy stays. Person only. Result: .accepted.
    case panelKeepCustomized(PanelKeepCustomizedParams)
    /// `panel.resetToBundled` (224, #1430): the host's copy goes to the Trash. Person only. Result: .accepted.
    case panelResetToBundled(PanelBundledParams)
    /// `panel.check` (209, #1426): one run of a panel without a tab; never a verb. Result: .panelChecked.
    case panelCheck(PanelCheckParams)
    /// `panel.choices` (238, #1569): one run that prints a prop's choices for the settings form. Person only. Result: .panelChoices.
    case panelChoices(PanelChoicesParams)
    /// `panel.image` (259, #1663): a remote image of a detail's Markdown, fetched by the daemon. Person only. Result: .panelImage.
    case panelImage(PanelImageParams)
    /// `panel.setImageHost` (259, #1663): allow a host's images in a panel, or take it back. Person only. Result: .accepted.
    case panelSetImageHost(PanelImageHostParams)
    /// `panel.setColumns` (265, #1567): the person's columns of a table in a panel tab. Person only. Result: .accepted.
    case panelSetColumns(PanelSetColumnsParams)
    /// `panel.render.answer` (211, #1427, ADR 0052): a Mac app's picture for the `panel.render` it was sent. Person only.
    /// Result: .accepted.
    case panelRenderAnswer(PanelRenderAnswerParams)
    /// Added in 54 (#257). Result: .accepted, then `ports` envelopes until `ports.unsubscribe`.
    case portsSubscribe(SessionTarget)
    /// Added in 54 (#257). Result: .accepted.
    case portsUnsubscribe(SessionTarget)
    /// `notifications.subscribe`: replace this connection's host-notification subscription (empty kinds = off); answered `.accepted`, then `notification` envelopes. Added in 59 (#177).
    case notificationsSubscribe(NotificationsSubscribeParams)
    /// `client.activity`: the person's presence at this client (#1127) -> `.accepted`; kept per connection, memory only.
    /// Added in 161.
    case clientActivity(ClientActivityParams)
    case accountList
    case accountCreate(AccountCreateParams)
    case accountRename(AccountRenameParams)
    case accountRemove(AccountRemoveParams)
    case accountRefresh(AccountTarget)
    case accountLogin(AccountLoginParams)
    case accountLoginSubmitCode(AccountLoginCodeParams)
    case accountLoginCancel(AccountTarget)
    case sessionSetAccount(SetAccountParams)
    case projectSetDefaultAccount(SetProjectAccountParams)
    case projectSetDefault(SetProjectDefaultParams)
    /// The Xcode choice (ADR 0031, #1066): `project.setXcode` answers `.project`, `session.setXcode` `.session` (nil clears);
    /// `xcode.list` answers `.xcodes` with the host's installed Xcodes. Added in 151.
    case projectSetXcode(ProjectXcodeParams)
    case sessionSetXcode(SessionXcodeParams)
    case xcodeList
    /// `project.setPlanApproval`: the person's per-project plan approval override -> `.project`. Person-only. Added in 152 (#1069).
    case projectSetPlanApproval(ProjectPlanApprovalParams)
    /// `project.setUITestsScreen`: whether the project's UI tests may take this Mac's screen without a VM (nil clears) ->
    /// `.project`. Added in 154 (#1011).
    case projectSetUITestsScreen(ProjectUITestsScreenParams)
    /// `account.setDefault`: set the host-wide default account (nil is the Default account); answered with `.defaultAccount`. Added in 33.
    case accountSetDefault(SetDefaultAccountParams)
    /// `usage.refresh`: re-read one account's usage now (its key: an account id or a System id); answered `.accepted`
    /// at once, the figures arrive on the `usage` event. The daemon may skip it (fresh, in flight, backing off). Added in 110.
    case usageRefresh(AccountTarget)
    /// `slashCommands.used`: the person ran a slash command; answered `.accepted`, the figures arrive on the
    /// `slashCommandUsage` event. Added in 112 (#824).
    case slashCommandUsed(SlashCommandUsedParams)
    case agentSetSettings(SetAgentSettingsParams)
    case pairingApprove(id: String)
    case pairingDeny(id: String)
    case deviceList
    case deviceRevoke(id: String)
    /// `push.register`: a paired phone tells this host how to push to it (ADR 0033); idempotent, replaces its previous
    /// registration -> `.accepted`. Paired remote devices only. `push.unregister` drops it -> `.accepted`. Added in 158 (#1125).
    case pushRegister(PushRegisterParams)
    case pushUnregister
    /// `push.test` (162, #1131): this host sends a test notification to one push-registered device (`deviceID`) or to every
    /// one (nil), past the away rule, the kinds and a foreground link, never past mute -> `.pushTest` (a result per
    /// device). Unknown `deviceID` -> `notFound`. Tools denied.
    case pushTest(PushTestParams)
    case remoteStatus
    case remoteConfigure(RemoteConfigureParams)
    case remoteInterfaces
    case invitationCreate
    case invitationCancel(id: String)
    /// `daemon.shutdown`: stop (or restart) the daemon; local connections only; answered `.accepted`. Added in 36.
    case daemonShutdown(DaemonShutdownParams)
    /// `daemon.cancelDrain`: give up a restart/quit waiting for idle agents (`DaemonShutdownParams.whenIdle`); local
    /// connections only; answered `.accepted` (also when no drain runs). Added in 89 (#494).
    case daemonCancelDrain
    /// `host.checkAccess`: re-probe whether the daemon has Full Disk Access; answered `.hostAccess`. Added in 44 (#243).
    case hostCheckAccess
    /// The UI-test VM images (#1045): read them again, set up the current Xcode's, cancel that, delete one. Each answers
    /// `.vmImage`. Person-only (tools denied). Added in 150.
    case vmImageStatus
    case vmImageSetup(VMImageSetupParams)
    case vmImageCancel
    case vmImageDelete(VMImageDeleteParams)
    /// `providers.check`: capture the login-shell environment now and re-probe every provider; answered `.providers`
    /// (also published as `providers` when it changed). Added in 85 (#457).
    case providersCheck
    /// `host.setSetting`: change one allowlisted host setting (`HostSettingKey`); answered `.accepted`, then `host.settings`. Added in 65 (#212).
    case hostSetSetting(HostSettingParams)
    /// `host.setUserShims`: install or remove the user-level `xcslot` shims (`xcslot shims install|uninstall`, user dir) ->
    /// `.accepted`, then `host.settings` (`userShimsInstalled`). Added in 154 (#1011).
    case hostSetUserShims(HostUserShimsParams)
    /// Simulator surface (#24), added in 60. `simulator.list` answers `.simulators`, `simulator.screenshot` answers
    /// `.simulatorScreenshot`, the rest `.accepted`.
    case simulatorList(SessionTarget)
    case simulatorBoot(SimulatorDeviceParams)
    case simulatorShutdown(SimulatorDeviceParams)
    case simulatorAttach(SimulatorDeviceParams)
    case simulatorDetach(SimulatorDeviceParams)
    case simulatorControl(SimulatorControlParams)
    case simulatorInput(SimulatorInputParams)
    case simulatorPointer(SimulatorPointerParams)
    case simulatorScreenshot(SimulatorScreenshotParams)
    /// Simulator client UI (#290), added in 67. `simulator.subscribe` answers `.accepted`, then `simulator` envelopes until
    /// `simulator.unsubscribe`; `simulator.openTab` answers `.simulatorTab`; the rest `.accepted`.
    case simulatorSubscribe(SessionTarget)
    case simulatorUnsubscribe(SessionTarget)
    case simulatorRecover(SimulatorDeviceParams)
    case simulatorButton(SimulatorButtonParams)
    /// 90° clockwise per call, answering `.accepted`; with `direction` or `orientation` (178, #1286) it turns that way and
    /// answers `.simulatorRotated`.
    case simulatorRotate(SimulatorRotateParams)
    /// The device must be shut down.
    case simulatorErase(SimulatorDeviceParams)
    case simulatorOpenTab(SimulatorOpenTabParams)
    /// `simulator.uiTree` answers `.simulatorUITree`; `simulator.app` and `simulator.text` answer `.accepted`. Added in 68 (#291).
    case simulatorUITree(SimulatorDeviceParams)
    case simulatorApp(SimulatorAppParams)
    case simulatorText(SimulatorTextParams)
    /// `simulator.fold`: set a foldable device's hinge angle (0...180); answers `.accepted`. Added in 69 (#293).
    case simulatorFold(SimulatorFoldParams)
    /// `simulator.frameImage`: a device frame's PNG by `frameID`; answers `.simulatorFrameImage`. Added in 74 (#351).
    case simulatorFrameImage(SimulatorFrameImageParams)
    /// `simulator.ensure`: answers `.simulatorDevice`. Added in 145 (#1017).
    case simulatorEnsure(SimulatorEnsureParams)
    /// `simulator.screenshot.read`: one chunk of a full-resolution capture; answers `.simulatorScreenshotChunk`. Added in 77 (#312).
    case simulatorScreenshotRead(SimulatorScreenshotReadParams)
    case simulatorSetTabDevice(SimulatorTabDeviceParams)
    /// `simulator.keep`: pin a booted device (or the session's booted owned ones) so nothing shuts it down for `minutes`
    /// (extends, never shortens); answers `.simulatorKept`. Added in 182 (#1306, ADR 0044).
    case simulatorKeep(SimulatorKeepParams)
    /// `simulator.services`: the session checkout's slimmed simulator services, after writing `set`/`unset` into its
    /// `.percolator.json`; answers `.simulatorServices`. Added in 185 (#1322, ADR 0045).
    case simulatorServices(SimulatorServicesParams)
    /// `simulator.setSound`: whether a simulator a test run holds plays its sound until that run ends; answered `.accepted`.
    /// Person-only (tools denied). Added in 243 (#1612).
    case simulatorSetSound(SimulatorSoundParams)
    /// Notes on an app's controls (#1648, ADR 0069), the person's alone. List: `.simulatorNotes`, changes arrive as the event
    /// `simulator.notes`; add takes a picture of the screen: `.simulatorNote`; the others `.accepted`. Added in 252.
    case simulatorNotesList(SimulatorNotesTarget)
    case simulatorNotesAdd(SimulatorNoteAddParams)
    case simulatorNotesEdit(SimulatorNoteEditParams)
    case simulatorNotesRemove(SimulatorNoteTarget)
    case simulatorNotesClear(SimulatorNotesTarget)
    case simulatorNotesSetAgent(SimulatorNoteAgentParams)
    case simulatorNotesSend(SimulatorNoteSendParams)
    /// `project.simulatorServices`: the project root checkout's slimmed simulator services, after writing `set`/`unset`
    /// into the project's `.percolator.json`; answers `.simulatorServices`. Person only. Added in 186 (#1323).
    case projectSimulatorServices(ProjectSimulatorServicesParams)
    /// `project.settings`: the settings of the project a session belongs to, after writing `changes` into one layer; answers
    /// `.project`. Agents' `project_settings` tool (own session only). Added in 196 (#1382).
    case projectSettings(ProjectSettingsParams)
    /// The setup chat's tool: runs the project's worktree setup in a throwaway worktree. Added in 272 (#1383).
    case projectTestSetup(SessionTarget)
    /// The setup chat's tool: the files the setup relies on, or that the person kept it as it is. Added in 276 (#1731).
    case projectRecordSetup(RecordSetupParams)
    /// `slots.subscribe`: follow the machine-wide build/test queue; answered with `.slotSnapshot`, then `slots` envelopes. Added in 46 (#192).
    case slotsSubscribe
    /// `slots.unsubscribe`: stop following the queue. Added in 46 (#192).
    case slotsUnsubscribe
    /// `slots.prioritize`: run the session's waiting jobs next; answered `.accepted`. Added in 46 (#192).
    case slotsPrioritize(SlotPrioritizeParams)
    /// `slots.cancel`: signal a queued or running job's `xcslot`; answered `.accepted`. Added in 46 (#192).
    case slotsCancel(SlotCancelParams)
    /// `slots.follow`: stream a job's xcslot timeline; answered with `.slotTimeline`, then `slots.timeline` envelopes.
    /// Many per connection (one per job; a second follow of a job replaces the first). Added in 99 (#706).
    case slotsFollow(SlotFollowParams)
    /// `slots.unfollow`: stop following a job's timeline; answered `.accepted` once its stream is done. Added in 99 (#706).
    case slotsUnfollow(SlotFollowParams)
    /// `slots.timelines`: the retained timelines, newest first; answered with `.slotTimelines`. Added in 99 (#706).
    case slotsTimelines
    /// `slots.simulatorSamples`: a booted simulator's last 15 minutes of samples, answered with `.slotSimulatorSamples`
    /// (empty for an unknown or shut-down udid). Tools denied. Added in 180 (#1304).
    case slotsSimulatorSamples(SlotSimulatorParams)
    /// `slots.simulatorShutdown`: shut a booted simulator down; answered `.accepted`. Person-only (tools denied),
    /// host-level. An owned device goes through the daemon's own shutdown, an outside one through `simctl shutdown`; a
    /// device that isn't booted is a success no-op; an invalid udid is `invalidRequest`. Added in 181 (#1305).
    case slotsSimulatorShutdown(SlotSimulatorParams)
    /// `slots.simulatorKeep`: the person pins a booted simulator; answered `.accepted`. Person-only (tools denied),
    /// host-level; a device that isn't booted is a success no-op; an invalid udid is `invalidRequest`. Added in 182 (#1306).
    case slotsSimulatorKeep(SlotSimulatorKeepParams)
    /// `slots.simulatorScreenshot`: a still of a booted simulator's screen (no attach, no hold), answered with
    /// `.slotSimulatorScreenshot`. Person-only (tools denied). Added in 183 (#1308).
    case slotsSimulatorScreenshot(SlotSimulatorParams)
    case sub(Topic)
    case unsub(Topic)

    public var method: String {
        switch self {
        case .hello: "hello"
        case .projectAdd: "project.add"
        case .hostBrowse: "host.browse"
        case .hostCheckDestination: "host.checkDestination"
        case .hostRepositories: "host.repositories"
        case .hostUsedRepositories: "host.usedRepositories"
        case .projectClone: "project.clone"
        case .projectCreate: "project.create"
        case .projectCancelClone: "project.cancelClone"
        case .projectTrust: "project.trust"
        case .projectSetTrust: "project.setTrust"
        case .projectTrustFile: "project.trustFile"
        case .projectUpdateSetting: "project.updateSetting"
        case .projectSetPanelSetting: "project.setPanelSetting"
        case .projectRename: "project.rename"
        case .projectResetName: "project.resetName"
        case .projectOpenWorkspace: "project.openWorkspace"
        case .projectSetUp: "project.setUp"
        case .projectDismissSetup: "project.dismissSetup"
        case .projectDismissSetupChange: "project.dismissSetupChange"
        case .projectRemove: "project.remove"
        case .sidebarApply: "sidebar.apply"
        case .sessionCreate: "session.create"
        case .sessionFork: "session.fork"
        case .sessionPreviewWorkspace: "session.previewWorkspace"
        case .sessionArchive: "session.archive"
        case .sessionUnarchive: "session.unarchive"
        case .sessionRename: "session.rename"
        case .sessionReport: "session.report"
        case .sessionSpawn: "session.spawn"
        case .sessionPlan: "session.plan"
        case .sessionPlanAnswer: "session.plan.answer"
        case .sessionRequestProject: "session.requestProject"
        case .sessionAnswerProjectRequest: "session.answerProjectRequest"
        case .sessionList: "session.list"
        case .sessionSend: "session.send"
        case .heldMessageAnswer: "session.heldMessage.answer"
        case .mergeQueueSubmit: "mergeQueue.submit"
        case .mergeQueueStatus: "mergeQueue.status"
        case .mergeQueueRemove: "mergeQueue.remove"
        case .mergeQueuePause: "mergeQueue.pause"
        case .mergeQueueResume: "mergeQueue.resume"
        case .mergeQueueLog: "mergeQueue.log"
        case .mergeQueueAnswerConsent: "mergeQueue.answerConsent"
        case .mergeQueueForgetConsent: "mergeQueue.forgetConsent"
        case .mergeQueueSetArchiveWhenLanded: "mergeQueue.setArchiveWhenLanded"
        case .mergeQueueUpdateFolder: "mergeQueue.updateFolder"
        case .sessionRevokePlan: "session.revokePlan"
        case .sessionDetach: "session.detach"
        case .sessionStop: "session.stop"
        case .projectBranches: "project.branches"
        case .projectIconImage: "project.iconImage"
        case .projectImportIcon: "project.importIcon"
        case .projectIconCandidates: "project.iconCandidates"
        case .projectEmptyWorktreePool: "project.emptyWorktreePool"
        case .diskUsage: "disk.usage"
        case .diskSkipped: "disk.skipped"
        case .diskReclaim: "disk.reclaim"
        case .linkPreview: "link.preview"
        case .layoutApply: "layout.apply"
        case .layoutReveal: "layout.reveal"
        case .sessionMarkSeen: "session.markSeen"
        case .sessionRunSetup: "session.runSetup"
        case .sessionVisible: "session.visible"
        case .browserOpen: "browser.open"
        case .browserSetAppearance: "browser.setAppearance"
        case .browserSetKeepAwake: "browser.setKeepAwake"
        case .browserSleepPicture: "browser.sleepPicture"
        case .browserFind: "browser.find"
        case .browserSetHeld: "browser.setHeld"
        case .browserNotesLookup: "browser.notes.lookup"
        case .browserNotesList: "browser.notes.list"
        case .browserNotesAdd: "browser.notes.add"
        case .browserNotesEdit: "browser.notes.edit"
        case .browserNotesRemove: "browser.notes.remove"
        case .browserNotesClear: "browser.notes.clear"
        case .browserNotesSetAgent: "browser.notes.setAgent"
        case .browserNotesSend: "browser.notes.send"
        case .browserNavigate: "browser.navigate"
        case .browserBack: "browser.back"
        case .browserForward: "browser.forward"
        case .browserReload: "browser.reload"
        case .browserGeometry: "browser.geometry"
        case .browserInput: "browser.input"
        case .browserZoom: "browser.zoom"
        case .browserControl: "browser.control"
        case .browserViewerAttach: "browser.viewer.attach"
        case .browserNativeAnswer: "browser.native.answer"
        case .browserMediaAttach: "browser.media.attach"
        case .browserMediaDetach: "browser.media.detach"
        case .browserCdp: "browser.cdp"
        case .browserSitesList: "browserSites.list"
        case .browserSitesRevoke: "browserSites.revoke"
        case .browserSitesAnswer: "browserSites.answer"
        case .browserSitesClear: "browserSites.clear"
        case .personApprovalAnswer: "person.approval.answer"
        case .browserInspectorOpen: "browser.inspector.open"
        case .browserInspectorClose: "browser.inspector.close"
        case .agentPrompt: "agent.prompt"
        case .agentInterrupt: "agent.interrupt"
        case .agentRespond: "agent.respond"
        case .agentSubscribe: "agent.subscribe"
        case .agentUnsubscribe: "agent.unsubscribe"
        case .agentHistory: "agent.history"
        case .agentToolResults: "agent.toolResults"
        case .historySearch: "history.search"
        case .historyRead: "history.read"
        case .agentClear: "agent.clear"
        case .agentCreate: "agent.create"
        case .agentClose: "agent.close"
        case .agentReopen: "agent.reopen"
        case .agentRename: "agent.rename"
        case .agentSetProvider: "agent.setProvider"
        case .agentCompact: "agent.compact"
        case .agentQueueSendNow: "agent.queueSendNow"
        case .agentQueueCancel: "agent.queueCancel"
        case .agentQueueTake: "agent.queueTake"
        case .attachmentBegin: "attachment.begin"
        case .attachmentFinish: "attachment.finish"
        case .attachmentCancel: "attachment.cancel"
        case .attachmentRead: "attachment.read"
        case .attachmentDerive: "attachment.derive"
        case .attachmentMovePending: "attachment.movePending"
        case .attachmentDiscardPending: "attachment.discardPending"
        case .taskOutput: "task.output"
        case .taskStop: "task.stop"
        case .terminalOpen: "terminal.open"
        case .terminalClose: "terminal.close"
        case .terminalRestart: "terminal.restart"
        case .terminalResize: "terminal.resize"
        case .terminalTheme: "terminal.theme"
        case .terminalSubscribe: "terminal.subscribe"
        case .terminalUnsubscribe: "terminal.unsubscribe"
        case .diffSubscribe: "diff.subscribe"
        case .diffUnsubscribe: "diff.unsubscribe"
        case .diffFile: "diff.file"
        case .diffBlob: "diff.blob"
        case .diffCommit: "diff.commit"
        case .filesList: "files.list"
        case .filesRead: "files.read"
        case .filesSearch: "files.search"
        case .filesSubscribe: "files.subscribe"
        case .filesUnsubscribe: "files.unsubscribe"
        case .filesReadRange: "files.readRange"
        case .filesWatch: "files.watch"
        case .filesUnwatch: "files.unwatch"
        case .editorOpen: "editor.open"
        case .editorEdit: "editor.edit"
        case .editorClose: "editor.close"
        case .editorSaveCopy: "editor.saveCopy"
        case .editorSelect: "editor.select"
        case .editorSelection: "editor.selection"
        case .previewOpen: "preview.open"
        case .panelOpen: "panel.open"
        case .panelSetState: "panel.setState"
        case .panelAct: "panel.act"
        case .panelView: "panel.view"
        case .panelTrust: "panel.trust"
        case .panelRefresh: "panel.refresh"
        case .panelList: "panel.list"
        case .panelCatalog: "panel.catalog"
        case .panelCustomize: "panel.customize"
        case .panelCompare: "panel.compare"
        case .panelChoices: "panel.choices"
        case .panelImage: "panel.image"
        case .panelSetImageHost: "panel.setImageHost"
        case .panelSetColumns: "panel.setColumns"
        case .panelKeepCustomized: "panel.keepCustomized"
        case .panelResetToBundled: "panel.resetToBundled"
        case .panelCheck: "panel.check"
        case .panelRenderAnswer: "panel.render.answer"
        case .portsSubscribe: "ports.subscribe"
        case .portsUnsubscribe: "ports.unsubscribe"
        case .notificationsSubscribe: "notifications.subscribe"
        case .clientActivity: "client.activity"
        case .accountList: "account.list"
        case .accountCreate: "account.create"
        case .accountRename: "account.rename"
        case .accountRemove: "account.remove"
        case .accountRefresh: "account.refresh"
        case .accountLogin: "account.login"
        case .accountLoginSubmitCode: "account.loginSubmitCode"
        case .accountLoginCancel: "account.loginCancel"
        case .sessionSetAccount: "session.setAccount"
        case .projectSetDefaultAccount: "project.setDefaultAccount"
        case .projectSetDefault: "project.setDefault"
        case .projectSetXcode: "project.setXcode"
        case .sessionSetXcode: "session.setXcode"
        case .xcodeList: "xcode.list"
        case .projectSetPlanApproval: "project.setPlanApproval"
        case .projectSetUITestsScreen: "project.setUITestsScreen"
        case .accountSetDefault: "account.setDefault"
        case .usageRefresh: "usage.refresh"
        case .slashCommandUsed: "slashCommands.used"
        case .agentSetSettings: "agent.setSettings"
        case .pairingApprove: "pairing.approve"
        case .pairingDeny: "pairing.deny"
        case .deviceList: "device.list"
        case .deviceRevoke: "device.revoke"
        case .pushRegister: "push.register"
        case .pushUnregister: "push.unregister"
        case .pushTest: "push.test"
        case .remoteStatus: "remote.status"
        case .remoteConfigure: "remote.configure"
        case .remoteInterfaces: "remote.interfaces"
        case .invitationCreate: "invitation.create"
        case .invitationCancel: "invitation.cancel"
        case .daemonShutdown: "daemon.shutdown"
        case .daemonCancelDrain: "daemon.cancelDrain"
        case .hostCheckAccess: "host.checkAccess"
        case .vmImageStatus: "vmImage.status"
        case .vmImageSetup: "vmImage.setup"
        case .vmImageCancel: "vmImage.cancel"
        case .vmImageDelete: "vmImage.delete"
        case .providersCheck: "providers.check"
        case .hostSetSetting: "host.setSetting"
        case .hostSetUserShims: "host.setUserShims"
        case .simulatorList: "simulator.list"
        case .simulatorBoot: "simulator.boot"
        case .simulatorShutdown: "simulator.shutdown"
        case .simulatorAttach: "simulator.attach"
        case .simulatorDetach: "simulator.detach"
        case .simulatorControl: "simulator.control"
        case .simulatorInput: "simulator.input"
        case .simulatorPointer: "simulator.pointer"
        case .simulatorScreenshot: "simulator.screenshot"
        case .simulatorSubscribe: "simulator.subscribe"
        case .simulatorUnsubscribe: "simulator.unsubscribe"
        case .simulatorRecover: "simulator.recover"
        case .simulatorButton: "simulator.button"
        case .simulatorRotate: "simulator.rotate"
        case .simulatorErase: "simulator.erase"
        case .simulatorOpenTab: "simulator.openTab"
        case .simulatorUITree: "simulator.uiTree"
        case .simulatorApp: "simulator.app"
        case .simulatorText: "simulator.text"
        case .simulatorFold: "simulator.fold"
        case .simulatorFrameImage: "simulator.frameImage"
        case .simulatorEnsure: "simulator.ensure"
        case .simulatorScreenshotRead: "simulator.screenshot.read"
        case .simulatorSetTabDevice: "simulator.setTabDevice"
        case .simulatorKeep: "simulator.keep"
        case .simulatorSetSound: "simulator.setSound"
        case .simulatorNotesList: "simulator.notes.list"
        case .simulatorNotesAdd: "simulator.notes.add"
        case .simulatorNotesEdit: "simulator.notes.edit"
        case .simulatorNotesRemove: "simulator.notes.remove"
        case .simulatorNotesClear: "simulator.notes.clear"
        case .simulatorNotesSetAgent: "simulator.notes.setAgent"
        case .simulatorNotesSend: "simulator.notes.send"
        case .simulatorServices: "simulator.services"
        case .projectSimulatorServices: "project.simulatorServices"
        case .projectSettings: "project.settings"
        case .projectTestSetup: "project.testSetup"
        case .projectRecordSetup: "project.recordSetup"
        case .slotsSubscribe: "slots.subscribe"
        case .slotsUnsubscribe: "slots.unsubscribe"
        case .slotsPrioritize: "slots.prioritize"
        case .slotsCancel: "slots.cancel"
        case .slotsFollow: "slots.follow"
        case .slotsUnfollow: "slots.unfollow"
        case .slotsTimelines: "slots.timelines"
        case .slotsSimulatorSamples: "slots.simulatorSamples"
        case .slotsSimulatorShutdown: "slots.simulatorShutdown"
        case .slotsSimulatorKeep: "slots.simulatorKeep"
        case .slotsSimulatorScreenshot: "slots.simulatorScreenshot"
        case .sub: "sub"
        case .unsub: "unsub"
        }
    }

    // swiftlint:disable:next function_body_length - one arm per request method
    func encodeParams<K: CodingKey>(into container: inout KeyedEncodingContainer<K>, key: K) throws {
        switch self {
        case .hello(let params): try container.encode(params, forKey: key)
        case .projectAdd(let params): try container.encode(params, forKey: key)
        case .hostBrowse(let params): try container.encode(params, forKey: key)
        case .hostCheckDestination(let params): try container.encode(params, forKey: key)
        case .hostRepositories(let params): try container.encode(params, forKey: key)
        case .hostUsedRepositories(let params): try container.encode(params, forKey: key)
        case .projectClone(let params): try container.encode(params, forKey: key)
        case .projectCreate(let params): try container.encode(params, forKey: key)
        case .projectCancelClone(let target): try container.encode(target, forKey: key)
        case .projectTrust(let params): try container.encode(params, forKey: key)
        case .projectSetTrust(let params): try container.encode(params, forKey: key)
        case .projectTrustFile(let params): try container.encode(params, forKey: key)
        case .projectUpdateSetting(let params): try container.encode(params, forKey: key)
        case .projectSetPanelSetting(let params): try container.encode(params, forKey: key)
        case .projectRename(let params): try container.encode(params, forKey: key)
        case .projectResetName(let params): try container.encode(params, forKey: key)
        case .projectOpenWorkspace(let params): try container.encode(params, forKey: key)
        case .projectSetUp(let params): try container.encode(params, forKey: key)
        case .projectDismissSetup(let params): try container.encode(params, forKey: key)
        case .projectDismissSetupChange(let params): try container.encode(params, forKey: key)
        case .projectRemove(let params): try container.encode(params, forKey: key)
        case .sidebarApply(let params): try container.encode(params, forKey: key)
        case .sessionCreate(let params): try container.encode(params, forKey: key)
        case .sessionFork(let params): try container.encode(params, forKey: key)
        case .sessionPreviewWorkspace(let params): try container.encode(params, forKey: key)
        case .sessionArchive(let params): try container.encode(params, forKey: key)
        case .sessionUnarchive(let target): try container.encode(target, forKey: key)
        case .sessionRename(let params): try container.encode(params, forKey: key)
        case .sessionReport(let params): try container.encode(params, forKey: key)
        case .sessionSpawn(let params): try container.encode(params, forKey: key)
        case .sessionPlan(let params): try container.encode(params, forKey: key)
        case .sessionPlanAnswer(let params): try container.encode(params, forKey: key)
        case .sessionRequestProject(let params): try container.encode(params, forKey: key)
        case .sessionAnswerProjectRequest(let params): try container.encode(params, forKey: key)
        case .sessionList(let params): try container.encode(params, forKey: key)
        case .sessionSend(let params): try container.encode(params, forKey: key)
        case .heldMessageAnswer(let params): try container.encode(params, forKey: key)
        case .mergeQueueSubmit(let params): try container.encode(params, forKey: key)
        case .mergeQueueStatus(let params): try container.encode(params, forKey: key)
        case .mergeQueueRemove(let params): try container.encode(params, forKey: key)
        case .mergeQueuePause(let params): try container.encode(params, forKey: key)
        case .mergeQueueResume(let params): try container.encode(params, forKey: key)
        case .mergeQueueLog(let params): try container.encode(params, forKey: key)
        case .mergeQueueAnswerConsent(let params): try container.encode(params, forKey: key)
        case .mergeQueueForgetConsent(let params): try container.encode(params, forKey: key)
        case .mergeQueueSetArchiveWhenLanded(let params): try container.encode(params, forKey: key)
        case .mergeQueueUpdateFolder(let params): try container.encode(params, forKey: key)
        case .sessionRevokePlan(let target): try container.encode(target, forKey: key)
        case .sessionDetach(let target): try container.encode(target, forKey: key)
        case .sessionStop(let target): try container.encode(target, forKey: key)
        case .projectBranches(let params): try container.encode(params, forKey: key)
        case .projectIconImage(let params): try container.encode(params, forKey: key)
        case .projectImportIcon(let params): try container.encode(params, forKey: key)
        case .projectIconCandidates(let params): try container.encode(params, forKey: key)
        case .projectEmptyWorktreePool(let params): try container.encode(params, forKey: key)
        case .diskUsage(let params): try container.encode(params, forKey: key)
        case .diskSkipped(let params): try container.encode(params, forKey: key)
        case .diskReclaim(let params): try container.encode(params, forKey: key)
        case .linkPreview(let params): try container.encode(params, forKey: key)
        case .layoutApply(let params): try container.encode(params, forKey: key)
        case .layoutReveal(let params): try container.encode(params, forKey: key)
        case .sessionMarkSeen(let params): try container.encode(params, forKey: key)
        case .sessionRunSetup(let params): try container.encode(params, forKey: key)
        case .sessionVisible(let params): try container.encode(params, forKey: key)
        case .browserOpen(let params): try container.encode(params, forKey: key)
        case .browserSetAppearance(let params): try container.encode(params, forKey: key)
        case .browserSetKeepAwake(let params): try container.encode(params, forKey: key)
        case .browserSleepPicture(let params): try container.encode(params, forKey: key)
        case .browserFind(let params): try container.encode(params, forKey: key)
        case .browserSetHeld(let params): try container.encode(params, forKey: key)
        case .browserNotesLookup(let params): try container.encode(params, forKey: key)
        case .browserNotesList(let params): try container.encode(params, forKey: key)
        case .browserNotesAdd(let params): try container.encode(params, forKey: key)
        case .browserNotesEdit(let params): try container.encode(params, forKey: key)
        case .browserNotesRemove(let params): try container.encode(params, forKey: key)
        case .browserNotesClear(let params): try container.encode(params, forKey: key)
        case .browserNotesSetAgent(let params): try container.encode(params, forKey: key)
        case .browserNotesSend(let params): try container.encode(params, forKey: key)
        case .browserNavigate(let params): try container.encode(params, forKey: key)
        case .browserBack(let target), .browserForward(let target), .browserReload(let target), .browserControl(let target):
            try container.encode(target, forKey: key)
        case .browserViewerAttach(let params): try container.encode(params, forKey: key)
        case .browserNativeAnswer(let params): try container.encode(params, forKey: key)
        case .browserMediaAttach(let params): try container.encode(params, forKey: key)
        case .browserMediaDetach(let params): try container.encode(params, forKey: key)
        case .browserCdp(let params): try container.encode(params, forKey: key)
        case .browserSitesList(let params): try container.encode(params, forKey: key)
        case .browserSitesRevoke(let params): try container.encode(params, forKey: key)
        case .browserSitesAnswer(let params): try container.encode(params, forKey: key)
        case .browserSitesClear(let params): try container.encode(params, forKey: key)
        case .personApprovalAnswer(let params): try container.encode(params, forKey: key)
        case .browserInspectorOpen(let target), .browserInspectorClose(let target): try container.encode(target, forKey: key)
        case .browserGeometry(let params): try container.encode(params, forKey: key)
        case .browserInput(let params): try container.encode(params, forKey: key)
        case .browserZoom(let params): try container.encode(params, forKey: key)
        case .agentPrompt(let params): try container.encode(params, forKey: key)
        case .agentInterrupt(let params): try container.encode(params, forKey: key)
        case .agentRespond(let params): try container.encode(params, forKey: key)
        case .agentSubscribe(let params): try container.encode(params, forKey: key)
        case .agentUnsubscribe(let params): try container.encode(params, forKey: key)
        case .agentHistory(let params): try container.encode(params, forKey: key)
        case .agentToolResults(let params): try container.encode(params, forKey: key)
        case .historySearch(let params): try container.encode(params, forKey: key)
        case .historyRead(let params): try container.encode(params, forKey: key)
        case .vmImageDelete(let params): try container.encode(params, forKey: key)
        case .vmImageSetup(let params): try container.encode(params, forKey: key)
        case .agentClear(let params): try container.encode(params, forKey: key)
        case .agentCreate(let params): try container.encode(params, forKey: key)
        case .agentClose(let params): try container.encode(params, forKey: key)
        case .agentReopen(let params): try container.encode(params, forKey: key)
        case .agentRename(let params): try container.encode(params, forKey: key)
        case .agentSetProvider(let params): try container.encode(params, forKey: key)
        case .agentCompact(let params): try container.encode(params, forKey: key)
        case .agentQueueSendNow(let params): try container.encode(params, forKey: key)
        case .agentQueueCancel(let params): try container.encode(params, forKey: key)
        case .agentQueueTake(let params): try container.encode(params, forKey: key)
        case .attachmentBegin(let params): try container.encode(params, forKey: key)
        case .attachmentFinish(let params), .attachmentCancel(let params): try container.encode(params, forKey: key)
        case .attachmentRead(let params): try container.encode(params, forKey: key)
        case .attachmentDerive(let params): try container.encode(params, forKey: key)
        case .attachmentMovePending(let params): try container.encode(params, forKey: key)
        case .attachmentDiscardPending(let params): try container.encode(params, forKey: key)
        case .taskOutput(let params): try container.encode(params, forKey: key)
        case .taskStop(let params): try container.encode(params, forKey: key)
        case .terminalOpen(let params): try container.encode(params, forKey: key)
        case .terminalClose(let params): try container.encode(params, forKey: key)
        case .terminalRestart(let params): try container.encode(params, forKey: key)
        case .terminalResize(let params): try container.encode(params, forKey: key)
        case .terminalTheme(let params): try container.encode(params, forKey: key)
        case .terminalSubscribe(let params): try container.encode(params, forKey: key)
        case .terminalUnsubscribe(let params): try container.encode(params, forKey: key)
        case .diffSubscribe(let params): try container.encode(params, forKey: key)
        case .diffUnsubscribe(let params): try container.encode(params, forKey: key)
        case .diffFile(let params): try container.encode(params, forKey: key)
        case .diffBlob(let params): try container.encode(params, forKey: key)
        case .diffCommit(let params): try container.encode(params, forKey: key)
        case .filesList(let params), .filesRead(let params): try container.encode(params, forKey: key)
        case .filesSearch(let params): try container.encode(params, forKey: key)
        case .filesSubscribe(let params), .filesUnsubscribe(let params): try container.encode(params, forKey: key)
        case .filesReadRange(let params): try container.encode(params, forKey: key)
        case .filesWatch(let params), .filesUnwatch(let params): try container.encode(params, forKey: key)
        case .editorOpen(let params): try container.encode(params, forKey: key)
        case .editorEdit(let params): try container.encode(params, forKey: key)
        case .editorClose(let params): try container.encode(params, forKey: key)
        case .editorSaveCopy(let params): try container.encode(params, forKey: key)
        case .editorSelect(let params): try container.encode(params, forKey: key)
        case .editorSelection(let params): try container.encode(params, forKey: key)
        case .previewOpen(let params): try container.encode(params, forKey: key)
        case .panelOpen(let params): try container.encode(params, forKey: key)
        case .panelSetState(let params): try container.encode(params, forKey: key)
        case .panelAct(let params): try container.encode(params, forKey: key)
        case .panelView(let target): try container.encode(target, forKey: key)
        case .panelTrust(let params): try container.encode(params, forKey: key)
        case .panelRefresh(let target): try container.encode(target, forKey: key)
        case .panelList(let params): try container.encode(params, forKey: key)
        case .panelCatalog(let params): try container.encode(params, forKey: key)
        case .panelCustomize(let params): try container.encode(params, forKey: key)
        case .panelCompare(let params): try container.encode(params, forKey: key)
        case .panelChoices(let params): try container.encode(params, forKey: key)
        case .panelImage(let params): try container.encode(params, forKey: key)
        case .panelSetImageHost(let params): try container.encode(params, forKey: key)
        case .panelSetColumns(let params): try container.encode(params, forKey: key)
        case .panelKeepCustomized(let params): try container.encode(params, forKey: key)
        case .panelResetToBundled(let params): try container.encode(params, forKey: key)
        case .panelCheck(let params): try container.encode(params, forKey: key)
        case .panelRenderAnswer(let params): try container.encode(params, forKey: key)
        case .portsSubscribe(let params), .portsUnsubscribe(let params): try container.encode(params, forKey: key)
        case .notificationsSubscribe(let params): try container.encode(params, forKey: key)
        case .clientActivity(let params): try container.encode(params, forKey: key)
        case .accountList: break
        case .accountCreate(let params): try container.encode(params, forKey: key)
        case .accountRename(let params): try container.encode(params, forKey: key)
        case .accountRemove(let params): try container.encode(params, forKey: key)
        case .accountRefresh(let params): try container.encode(params, forKey: key)
        case .accountLogin(let params): try container.encode(params, forKey: key)
        case .accountLoginSubmitCode(let params): try container.encode(params, forKey: key)
        case .accountLoginCancel(let params): try container.encode(params, forKey: key)
        case .sessionSetAccount(let params): try container.encode(params, forKey: key)
        case .projectSetDefaultAccount(let params): try container.encode(params, forKey: key)
        case .projectSetDefault(let params): try container.encode(params, forKey: key)
        case .projectSetXcode(let params): try container.encode(params, forKey: key)
        case .sessionSetXcode(let params): try container.encode(params, forKey: key)
        case .projectSetPlanApproval(let params): try container.encode(params, forKey: key)
        case .projectSetUITestsScreen(let params): try container.encode(params, forKey: key)
        case .accountSetDefault(let params): try container.encode(params, forKey: key)
        case .usageRefresh(let params): try container.encode(params, forKey: key)
        case .slashCommandUsed(let params): try container.encode(params, forKey: key)
        case .agentSetSettings(let params): try container.encode(params, forKey: key)
        case .pairingApprove(let id), .pairingDeny(let id), .deviceRevoke(let id), .invitationCancel(let id): try container.encode(id, forKey: key)
        case .daemonShutdown(let params): try container.encode(params, forKey: key)
        case .slotsPrioritize(let params): try container.encode(params, forKey: key)
        case .slotsCancel(let params): try container.encode(params, forKey: key)
        case .slotsFollow(let params), .slotsUnfollow(let params): try container.encode(params, forKey: key)
        case .slotsSimulatorSamples(let params), .slotsSimulatorShutdown(let params), .slotsSimulatorScreenshot(let params):
            try container.encode(params, forKey: key)
        case .slotsSimulatorKeep(let params): try container.encode(params, forKey: key)
        case .simulatorKeep(let params): try container.encode(params, forKey: key)
        case .simulatorSetSound(let params): try container.encode(params, forKey: key)
        case .simulatorNotesList(let params): try container.encode(params, forKey: key)
        case .simulatorNotesAdd(let params): try container.encode(params, forKey: key)
        case .simulatorNotesEdit(let params): try container.encode(params, forKey: key)
        case .simulatorNotesRemove(let params): try container.encode(params, forKey: key)
        case .simulatorNotesClear(let params): try container.encode(params, forKey: key)
        case .simulatorNotesSetAgent(let params): try container.encode(params, forKey: key)
        case .simulatorNotesSend(let params): try container.encode(params, forKey: key)
        case .simulatorServices(let params): try container.encode(params, forKey: key)
        case .projectSimulatorServices(let params): try container.encode(params, forKey: key)
        case .projectSettings(let params): try container.encode(params, forKey: key)
        case .projectTestSetup(let params): try container.encode(params, forKey: key)
        case .projectRecordSetup(let params): try container.encode(params, forKey: key)
        case .hostSetSetting(let params): try container.encode(params, forKey: key)
        case .hostSetUserShims(let params): try container.encode(params, forKey: key)
        case .simulatorList(let params): try container.encode(params, forKey: key)
        case .simulatorBoot(let params), .simulatorShutdown(let params), .simulatorAttach(let params),
             .simulatorDetach(let params): try container.encode(params, forKey: key)
        case .simulatorControl(let params): try container.encode(params, forKey: key)
        case .simulatorInput(let params): try container.encode(params, forKey: key)
        case .simulatorPointer(let params): try container.encode(params, forKey: key)
        case .simulatorScreenshot(let params): try container.encode(params, forKey: key)
        case .simulatorSubscribe(let params), .simulatorUnsubscribe(let params): try container.encode(params, forKey: key)
        case .simulatorRecover(let params), .simulatorErase(let params): try container.encode(params, forKey: key)
        case .simulatorRotate(let params): try container.encode(params, forKey: key)
        case .simulatorButton(let params): try container.encode(params, forKey: key)
        case .simulatorOpenTab(let params): try container.encode(params, forKey: key)
        case .simulatorUITree(let params): try container.encode(params, forKey: key)
        case .simulatorApp(let params): try container.encode(params, forKey: key)
        case .simulatorText(let params): try container.encode(params, forKey: key)
        case .simulatorFold(let params): try container.encode(params, forKey: key)
        case .simulatorFrameImage(let params): try container.encode(params, forKey: key)
        case .simulatorEnsure(let params): try container.encode(params, forKey: key)
        case .simulatorScreenshotRead(let params): try container.encode(params, forKey: key)
        case .simulatorSetTabDevice(let params): try container.encode(params, forKey: key)
        case .sub(let topic), .unsub(let topic): try container.encode(topic, forKey: key)
        case .remoteConfigure(let params): try container.encode(params, forKey: key)
        case .pushRegister(let params): try container.encode(params, forKey: key)
        case .pushTest(let params): try container.encode(params, forKey: key)
        case .deviceList, .remoteStatus, .remoteInterfaces, .invitationCreate, .hostCheckAccess, .vmImageStatus,
             .vmImageCancel, .providersCheck, .slotsSubscribe, .slotsUnsubscribe, .slotsTimelines,
            .daemonCancelDrain, .xcodeList, .pushUnregister: break
        }
    }

    // swiftlint:disable:next function_body_length - one arm per request method
    static func decode<K: CodingKey>(method: String, from container: KeyedDecodingContainer<K>, key: K) throws -> Request {
        switch method {
        case "hello": .hello(try container.decode(Hello.self, forKey: key))
        case "project.add": .projectAdd(try container.decode(ProjectAddParams.self, forKey: key))
        case "host.browse": .hostBrowse(try container.decodeIfPresent(HostBrowseParams.self, forKey: key) ?? HostBrowseParams())
        case "host.checkDestination": .hostCheckDestination(try container.decode(HostDestinationParams.self, forKey: key))
        case "host.repositories": .hostRepositories(try container.decode(HostRepositoriesParams.self, forKey: key))
        case "host.usedRepositories": .hostUsedRepositories(try container.decode(HostUsedRepositoriesParams.self, forKey: key))
        case "project.create": .projectCreate(try container.decode(ProjectCreateParams.self, forKey: key))
        case "project.clone": .projectClone(try container.decode(ProjectCloneParams.self, forKey: key))
        case "project.cancelClone": .projectCancelClone(try container.decode(ProjectCloneTarget.self, forKey: key))
        case "project.trust": .projectTrust(try container.decode(ProjectTrustTarget.self, forKey: key))
        case "project.setTrust": .projectSetTrust(try container.decode(SetTrustParams.self, forKey: key))
        case "project.trustFile": .projectTrustFile(try container.decode(TrustFileParams.self, forKey: key))
        case "project.updateSetting": .projectUpdateSetting(try container.decode(UpdateProjectSettingParams.self, forKey: key))
        case "project.setPanelSetting": .projectSetPanelSetting(try container.decode(SetPanelSettingParams.self, forKey: key))
        case "project.rename": .projectRename(try container.decode(ProjectRenameParams.self, forKey: key))
        case "project.resetName": .projectResetName(try container.decode(ProjectTarget.self, forKey: key))
        case "project.openWorkspace": .projectOpenWorkspace(try container.decode(ProjectTarget.self, forKey: key))
        case "project.setUp": .projectSetUp(try container.decode(ProjectTarget.self, forKey: key))
        case "project.dismissSetup": .projectDismissSetup(try container.decode(ProjectTarget.self, forKey: key))
        case "project.dismissSetupChange": .projectDismissSetupChange(try container.decode(DismissSetupChangeParams.self, forKey: key))
        case "project.remove": .projectRemove(try container.decode(ProjectRemoveParams.self, forKey: key))
        case "sidebar.apply": .sidebarApply(try container.decode(SidebarApplyParams.self, forKey: key))
        case "session.create": .sessionCreate(try container.decode(SessionCreateParams.self, forKey: key))
        case "session.fork": .sessionFork(try container.decode(SessionForkParams.self, forKey: key))
        case "session.previewWorkspace": .sessionPreviewWorkspace(try container.decode(SessionPreviewParams.self, forKey: key))
        case "session.archive": .sessionArchive(try container.decode(SessionArchiveParams.self, forKey: key))
        case "session.unarchive": .sessionUnarchive(try container.decode(SessionTarget.self, forKey: key))
        case "session.rename": .sessionRename(try container.decode(SessionRenameParams.self, forKey: key))
        case "session.report": .sessionReport(try container.decode(SessionReportParams.self, forKey: key))
        case "session.spawn": .sessionSpawn(try container.decode(SessionSpawnParams.self, forKey: key))
        case "session.plan": .sessionPlan(try container.decode(SessionPlanParams.self, forKey: key))
        case "session.plan.answer": .sessionPlanAnswer(try container.decode(SpawnPlanAnswerParams.self, forKey: key))
        case "session.requestProject": .sessionRequestProject(try container.decode(ProjectRequestParams.self, forKey: key))
        case "session.answerProjectRequest": .sessionAnswerProjectRequest(try container.decode(ProjectRequestAnswerParams.self, forKey: key))
        case "session.list": .sessionList(try container.decode(SessionListParams.self, forKey: key))
        case "session.send": .sessionSend(try container.decode(SessionSendParams.self, forKey: key))
        case "session.heldMessage.answer": .heldMessageAnswer(try container.decode(HeldMessageAnswerParams.self, forKey: key))
        case "mergeQueue.submit": .mergeQueueSubmit(try container.decode(MergeQueueSubmitParams.self, forKey: key))
        case "mergeQueue.status": .mergeQueueStatus(try container.decode(SessionTarget.self, forKey: key))
        case "mergeQueue.remove": .mergeQueueRemove(try container.decode(MergeQueueRemoveParams.self, forKey: key))
        case "mergeQueue.pause": .mergeQueuePause(try container.decode(ProjectTarget.self, forKey: key))
        case "mergeQueue.resume": .mergeQueueResume(try container.decode(ProjectTarget.self, forKey: key))
        case "mergeQueue.log": .mergeQueueLog(try container.decode(MergeQueueLogParams.self, forKey: key))
        case "mergeQueue.answerConsent": .mergeQueueAnswerConsent(try container.decode(MergeQueueConsentAnswerParams.self, forKey: key))
        case "mergeQueue.forgetConsent": .mergeQueueForgetConsent(try container.decode(ProjectTarget.self, forKey: key))
        case "mergeQueue.setArchiveWhenLanded": .mergeQueueSetArchiveWhenLanded(try container.decode(MergeQueueArchiveParams.self, forKey: key))
        case "mergeQueue.updateFolder": .mergeQueueUpdateFolder(try container.decode(MergeQueueUpdateFolderParams.self, forKey: key))
        case "session.revokePlan": .sessionRevokePlan(try container.decode(SessionTarget.self, forKey: key))
        case "session.detach": .sessionDetach(try container.decode(SessionTarget.self, forKey: key))
        case "session.stop": .sessionStop(try container.decode(SessionTarget.self, forKey: key))
        case "project.branches": .projectBranches(try container.decode(ProjectBranchesParams.self, forKey: key))
        case "project.iconImage": .projectIconImage(try container.decode(ProjectIconImageParams.self, forKey: key))
        case "project.importIcon": .projectImportIcon(try container.decode(ImportProjectIconParams.self, forKey: key))
        case "project.iconCandidates": .projectIconCandidates(try container.decode(ProjectIconCandidatesParams.self, forKey: key))
        case "project.emptyWorktreePool": .projectEmptyWorktreePool(try container.decode(ProjectTarget.self, forKey: key))
        case "disk.usage": .diskUsage(try container.decode(DiskUsageParams.self, forKey: key))
        case "disk.skipped": .diskSkipped(try container.decode(DiskSkippedParams.self, forKey: key))
        case "disk.reclaim": .diskReclaim(try container.decode(DiskReclaimParams.self, forKey: key))
        case "link.preview": .linkPreview(try container.decode(LinkPreviewParams.self, forKey: key))
        case "layout.apply": .layoutApply(try container.decode(LayoutApplyParams.self, forKey: key))
        case "layout.reveal": .layoutReveal(try container.decode(LayoutRevealParams.self, forKey: key))
        case "session.markSeen": .sessionMarkSeen(try container.decode(SessionSeenParams.self, forKey: key))
        case "session.runSetup": .sessionRunSetup(try container.decode(SessionTarget.self, forKey: key))
        case "session.visible": .sessionVisible(try container.decode(SessionVisibleParams.self, forKey: key))
        case "browser.open": .browserOpen(try container.decode(BrowserOpenParams.self, forKey: key))
        case "browser.setAppearance": .browserSetAppearance(try container.decode(BrowserSetAppearanceParams.self, forKey: key))
        case "browser.setKeepAwake": .browserSetKeepAwake(try container.decode(BrowserSetKeepAwakeParams.self, forKey: key))
        case "browser.sleepPicture": .browserSleepPicture(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.find": .browserFind(try container.decode(BrowserFindParams.self, forKey: key))
        case "browser.setHeld": .browserSetHeld(try container.decode(BrowserSetHeldParams.self, forKey: key))
        case "browser.notes.lookup": .browserNotesLookup(try container.decode(BrowserNoteLookupParams.self, forKey: key))
        case "browser.notes.list": .browserNotesList(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.notes.add": .browserNotesAdd(try container.decode(BrowserNoteAddParams.self, forKey: key))
        case "browser.notes.edit": .browserNotesEdit(try container.decode(BrowserNoteEditParams.self, forKey: key))
        case "browser.notes.remove": .browserNotesRemove(try container.decode(BrowserNoteTarget.self, forKey: key))
        case "browser.notes.clear": .browserNotesClear(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.notes.setAgent": .browserNotesSetAgent(try container.decode(BrowserNoteAgentParams.self, forKey: key))
        case "browser.notes.send": .browserNotesSend(try container.decode(BrowserNoteSendParams.self, forKey: key))
        case "browser.navigate": .browserNavigate(try container.decode(BrowserNavigateParams.self, forKey: key))
        case "browser.back": .browserBack(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.forward": .browserForward(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.reload": .browserReload(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.geometry": .browserGeometry(try container.decode(BrowserGeometryParams.self, forKey: key))
        case "browser.input": .browserInput(try container.decode(BrowserInputParams.self, forKey: key))
        case "browser.zoom": .browserZoom(try container.decode(BrowserZoomParams.self, forKey: key))
        case "browser.control": .browserControl(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.viewer.attach": .browserViewerAttach(try container.decode(BrowserViewerAttachParams.self, forKey: key))
        case "browser.native.answer": .browserNativeAnswer(try container.decode(BrowserNativeAnswerParams.self, forKey: key))
        case "browser.media.attach": .browserMediaAttach(try container.decode(BrowserMediaAttachParams.self, forKey: key))
        case "browser.media.detach": .browserMediaDetach(try container.decode(BrowserMediaDetachParams.self, forKey: key))
        case "browser.cdp": .browserCdp(try container.decode(BrowserCdpParams.self, forKey: key))
        case "browserSites.list": .browserSitesList(try container.decode(BrowserSitesProject.self, forKey: key))
        case "browserSites.revoke": .browserSitesRevoke(try container.decode(BrowserSitesRevokeParams.self, forKey: key))
        case "browserSites.answer": .browserSitesAnswer(try container.decode(BrowserSitesAnswerParams.self, forKey: key))
        case "browserSites.clear": .browserSitesClear(try container.decode(BrowserSitesClearParams.self, forKey: key))
        case "person.approval.answer": .personApprovalAnswer(try container.decode(PersonApprovalAnswerParams.self, forKey: key))
        case "browser.inspector.open": .browserInspectorOpen(try container.decode(BrowserTabTarget.self, forKey: key))
        case "browser.inspector.close": .browserInspectorClose(try container.decode(BrowserTabTarget.self, forKey: key))
        case "agent.prompt": .agentPrompt(try container.decode(AgentPromptParams.self, forKey: key))
        case "agent.interrupt": .agentInterrupt(try container.decode(AgentTarget.self, forKey: key))
        case "agent.respond": .agentRespond(try container.decode(AgentRespondParams.self, forKey: key))
        case "agent.subscribe": .agentSubscribe(try container.decode(AgentTarget.self, forKey: key))
        case "agent.unsubscribe": .agentUnsubscribe(try container.decode(AgentTarget.self, forKey: key))
        case "agent.history": .agentHistory(try container.decode(AgentHistoryParams.self, forKey: key))
        case "agent.toolResults": .agentToolResults(try container.decode(AgentToolResultsParams.self, forKey: key))
        case "history.search": .historySearch(try container.decode(HistorySearchParams.self, forKey: key))
        case "history.read": .historyRead(try container.decode(HistoryReadParams.self, forKey: key))
        case "agent.clear": .agentClear(try container.decode(AgentTarget.self, forKey: key))
        case "agent.create": .agentCreate(try container.decode(AgentCreateParams.self, forKey: key))
        case "agent.close": .agentClose(try container.decode(AgentCloseParams.self, forKey: key))
        case "agent.reopen": .agentReopen(try container.decode(AgentTarget.self, forKey: key))
        case "agent.rename": .agentRename(try container.decode(AgentRenameParams.self, forKey: key))
        case "agent.setProvider": .agentSetProvider(try container.decode(AgentSetProviderParams.self, forKey: key))
        case "agent.compact": .agentCompact(try container.decode(AgentCompactParams.self, forKey: key))
        case "agent.queueSendNow": .agentQueueSendNow(try container.decode(QueuedPromptTarget.self, forKey: key))
        case "agent.queueCancel": .agentQueueCancel(try container.decode(QueuedPromptTarget.self, forKey: key))
        case "agent.queueTake": .agentQueueTake(try container.decode(QueuedPromptTarget.self, forKey: key))
        case "attachment.begin": .attachmentBegin(try container.decode(AttachmentBeginParams.self, forKey: key))
        case "attachment.finish": .attachmentFinish(try container.decode(AttachmentUploadTarget.self, forKey: key))
        case "attachment.cancel": .attachmentCancel(try container.decode(AttachmentUploadTarget.self, forKey: key))
        case "attachment.read": .attachmentRead(try container.decode(AttachmentReadParams.self, forKey: key))
        case "attachment.derive": .attachmentDerive(try container.decode(AttachmentDeriveParams.self, forKey: key))
        case "attachment.movePending": .attachmentMovePending(try container.decode(AttachmentMovePendingParams.self, forKey: key))
        case "attachment.discardPending": .attachmentDiscardPending(try container.decode(AttachmentDiscardPendingParams.self, forKey: key))
        case "task.output": .taskOutput(try container.decode(TaskOutputParams.self, forKey: key))
        case "task.stop": .taskStop(try container.decode(TaskStopParams.self, forKey: key))
        case "terminal.open": .terminalOpen(try container.decode(TerminalOpenParams.self, forKey: key))
        case "terminal.close": .terminalClose(try container.decode(TerminalTarget.self, forKey: key))
        case "terminal.restart": .terminalRestart(try container.decode(TerminalRestartParams.self, forKey: key))
        case "terminal.resize": .terminalResize(try container.decode(TerminalResizeParams.self, forKey: key))
        case "terminal.theme": .terminalTheme(try container.decode(TerminalThemeParams.self, forKey: key))
        case "terminal.subscribe": .terminalSubscribe(try container.decode(TerminalSubscribeParams.self, forKey: key))
        case "terminal.unsubscribe": .terminalUnsubscribe(try container.decode(TerminalTarget.self, forKey: key))
        case "diff.subscribe": .diffSubscribe(try container.decode(DiffSubscribeParams.self, forKey: key))
        case "diff.unsubscribe": .diffUnsubscribe(try container.decode(DiffSubscribeParams.self, forKey: key))
        case "diff.file": .diffFile(try container.decode(DiffFileParams.self, forKey: key))
        case "diff.blob": .diffBlob(try container.decode(DiffBlobParams.self, forKey: key))
        case "diff.commit": .diffCommit(try container.decode(DiffCommitParams.self, forKey: key))
        case "files.list": .filesList(try container.decode(FilePathParams.self, forKey: key))
        case "files.read": .filesRead(try container.decode(FilePathParams.self, forKey: key))
        case "files.search": .filesSearch(try container.decode(FileSearchParams.self, forKey: key))
        case "files.subscribe": .filesSubscribe(try container.decode(SessionTarget.self, forKey: key))
        case "files.unsubscribe": .filesUnsubscribe(try container.decode(SessionTarget.self, forKey: key))
        case "files.readRange": .filesReadRange(try container.decode(FileRangeParams.self, forKey: key))
        case "files.watch": .filesWatch(try container.decode(FilePathParams.self, forKey: key))
        case "files.unwatch": .filesUnwatch(try container.decode(FilePathParams.self, forKey: key))
        case "editor.open": .editorOpen(try container.decode(EditorOpenParams.self, forKey: key))
        case "editor.edit": .editorEdit(try container.decode(EditorEditParams.self, forKey: key))
        case "editor.close": .editorClose(try container.decode(EditorBufferTarget.self, forKey: key))
        case "editor.saveCopy": .editorSaveCopy(try container.decode(EditorSaveCopyParams.self, forKey: key))
        case "editor.select": .editorSelect(try container.decode(EditorSelectParams.self, forKey: key))
        case "editor.selection": .editorSelection(try container.decode(SessionTarget.self, forKey: key))
        case "preview.open": .previewOpen(try container.decode(PreviewOpenParams.self, forKey: key))
        case "panel.open": .panelOpen(try container.decode(PanelOpenParams.self, forKey: key))
        case "panel.setState": .panelSetState(try container.decode(PanelSetStateParams.self, forKey: key))
        case "panel.act": .panelAct(try container.decode(PanelActParams.self, forKey: key))
        case "panel.view": .panelView(try container.decode(PanelTabTarget.self, forKey: key))
        case "panel.trust": .panelTrust(try container.decode(PanelTrustParams.self, forKey: key))
        case "panel.refresh": .panelRefresh(try container.decode(PanelTabTarget.self, forKey: key))
        case "panel.list": .panelList(try container.decode(PanelListParams.self, forKey: key))
        case "panel.catalog": .panelCatalog(try container.decode(PanelCatalogParams.self, forKey: key))
        case "panel.customize": .panelCustomize(try container.decode(PanelBundledParams.self, forKey: key))
        case "panel.compare": .panelCompare(try container.decode(PanelBundledParams.self, forKey: key))
        case "panel.choices": .panelChoices(try container.decode(PanelChoicesParams.self, forKey: key))
        case "panel.image": .panelImage(try container.decode(PanelImageParams.self, forKey: key))
        case "panel.setImageHost": .panelSetImageHost(try container.decode(PanelImageHostParams.self, forKey: key))
        case "panel.setColumns": .panelSetColumns(try container.decode(PanelSetColumnsParams.self, forKey: key))
        case "panel.keepCustomized": .panelKeepCustomized(try container.decode(PanelKeepCustomizedParams.self, forKey: key))
        case "panel.resetToBundled": .panelResetToBundled(try container.decode(PanelBundledParams.self, forKey: key))
        case "panel.check": .panelCheck(try container.decode(PanelCheckParams.self, forKey: key))
        case "panel.render.answer": .panelRenderAnswer(try container.decode(PanelRenderAnswerParams.self, forKey: key))
        case "ports.subscribe": .portsSubscribe(try container.decode(SessionTarget.self, forKey: key))
        case "ports.unsubscribe": .portsUnsubscribe(try container.decode(SessionTarget.self, forKey: key))
        case "notifications.subscribe": .notificationsSubscribe(try container.decode(NotificationsSubscribeParams.self, forKey: key))
        case "client.activity": .clientActivity(try container.decode(ClientActivityParams.self, forKey: key))
        case "account.list": .accountList
        case "account.create": .accountCreate(try container.decode(AccountCreateParams.self, forKey: key))
        case "account.rename": .accountRename(try container.decode(AccountRenameParams.self, forKey: key))
        case "account.remove": .accountRemove(try container.decode(AccountRemoveParams.self, forKey: key))
        case "account.refresh": .accountRefresh(try container.decode(AccountTarget.self, forKey: key))
        case "account.login": .accountLogin(try container.decode(AccountLoginParams.self, forKey: key))
        case "account.loginSubmitCode": .accountLoginSubmitCode(try container.decode(AccountLoginCodeParams.self, forKey: key))
        case "account.loginCancel": .accountLoginCancel(try container.decode(AccountTarget.self, forKey: key))
        case "session.setAccount": .sessionSetAccount(try container.decode(SetAccountParams.self, forKey: key))
        case "project.setDefaultAccount": .projectSetDefaultAccount(try container.decode(SetProjectAccountParams.self, forKey: key))
        case "project.setDefault": .projectSetDefault(try container.decode(SetProjectDefaultParams.self, forKey: key))
        case "project.setXcode": .projectSetXcode(try container.decode(ProjectXcodeParams.self, forKey: key))
        case "session.setXcode": .sessionSetXcode(try container.decode(SessionXcodeParams.self, forKey: key))
        case "xcode.list": .xcodeList
        case "project.setPlanApproval": .projectSetPlanApproval(try container.decode(ProjectPlanApprovalParams.self, forKey: key))
        case "project.setUITestsScreen": .projectSetUITestsScreen(try container.decode(ProjectUITestsScreenParams.self, forKey: key))
        case "account.setDefault": .accountSetDefault(try container.decode(SetDefaultAccountParams.self, forKey: key))
        case "usage.refresh": .usageRefresh(try container.decode(AccountTarget.self, forKey: key))
        case "slashCommands.used": .slashCommandUsed(try container.decode(SlashCommandUsedParams.self, forKey: key))
        case "agent.setSettings": .agentSetSettings(try container.decode(SetAgentSettingsParams.self, forKey: key))
        case "pairing.approve": .pairingApprove(id: try container.decode(String.self, forKey: key))
        case "pairing.deny": .pairingDeny(id: try container.decode(String.self, forKey: key))
        case "device.list": .deviceList
        case "device.revoke": .deviceRevoke(id: try container.decode(String.self, forKey: key))
        case "push.register": .pushRegister(try container.decode(PushRegisterParams.self, forKey: key))
        case "push.unregister": .pushUnregister
        case "push.test": .pushTest(try container.decodeIfPresent(PushTestParams.self, forKey: key) ?? PushTestParams())
        case "remote.status": .remoteStatus
        case "remote.configure": .remoteConfigure(try container.decode(RemoteConfigureParams.self, forKey: key))
        case "remote.interfaces": .remoteInterfaces
        case "invitation.create": .invitationCreate
        case "invitation.cancel": .invitationCancel(id: try container.decode(String.self, forKey: key))
        case "daemon.shutdown": .daemonShutdown(try container.decodeIfPresent(DaemonShutdownParams.self, forKey: key) ?? DaemonShutdownParams())
        case "host.checkAccess": .hostCheckAccess
        case "vmImage.status": .vmImageStatus
        case "vmImage.setup": .vmImageSetup(try container.decodeIfPresent(VMImageSetupParams.self, forKey: key) ?? VMImageSetupParams())
        case "vmImage.cancel": .vmImageCancel
        case "vmImage.delete": .vmImageDelete(try container.decode(VMImageDeleteParams.self, forKey: key))
        case "providers.check": .providersCheck
        case "daemon.cancelDrain": .daemonCancelDrain
        case "host.setSetting": .hostSetSetting(try container.decode(HostSettingParams.self, forKey: key))
        case "host.setUserShims": .hostSetUserShims(try container.decode(HostUserShimsParams.self, forKey: key))
        case "simulator.list": .simulatorList(try container.decode(SessionTarget.self, forKey: key))
        case "simulator.boot": .simulatorBoot(try container.decode(SimulatorDeviceParams.self, forKey: key))
        case "simulator.shutdown": .simulatorShutdown(try container.decode(SimulatorDeviceParams.self, forKey: key))
        case "simulator.attach": .simulatorAttach(try container.decode(SimulatorDeviceParams.self, forKey: key))
        case "simulator.detach": .simulatorDetach(try container.decode(SimulatorDeviceParams.self, forKey: key))
        case "simulator.control": .simulatorControl(try container.decode(SimulatorControlParams.self, forKey: key))
        case "simulator.input": .simulatorInput(try container.decode(SimulatorInputParams.self, forKey: key))
        case "simulator.pointer": .simulatorPointer(try container.decode(SimulatorPointerParams.self, forKey: key))
        case "simulator.screenshot": .simulatorScreenshot(try container.decode(SimulatorScreenshotParams.self, forKey: key))
        case "simulator.subscribe": .simulatorSubscribe(try container.decode(SessionTarget.self, forKey: key))
        case "simulator.unsubscribe": .simulatorUnsubscribe(try container.decode(SessionTarget.self, forKey: key))
        case "simulator.recover": .simulatorRecover(try container.decode(SimulatorDeviceParams.self, forKey: key))
        case "simulator.button": .simulatorButton(try container.decode(SimulatorButtonParams.self, forKey: key))
        case "simulator.rotate": .simulatorRotate(try container.decode(SimulatorRotateParams.self, forKey: key))
        case "simulator.erase": .simulatorErase(try container.decode(SimulatorDeviceParams.self, forKey: key))
        case "simulator.openTab": .simulatorOpenTab(try container.decode(SimulatorOpenTabParams.self, forKey: key))
        case "simulator.uiTree": .simulatorUITree(try container.decode(SimulatorDeviceParams.self, forKey: key))
        case "simulator.app": .simulatorApp(try container.decode(SimulatorAppParams.self, forKey: key))
        case "simulator.text": .simulatorText(try container.decode(SimulatorTextParams.self, forKey: key))
        case "simulator.fold": .simulatorFold(try container.decode(SimulatorFoldParams.self, forKey: key))
        case "simulator.frameImage": .simulatorFrameImage(try container.decode(SimulatorFrameImageParams.self, forKey: key))
        case "simulator.ensure": .simulatorEnsure(try container.decode(SimulatorEnsureParams.self, forKey: key))
        case "simulator.screenshot.read": .simulatorScreenshotRead(try container.decode(SimulatorScreenshotReadParams.self, forKey: key))
        case "simulator.setTabDevice": .simulatorSetTabDevice(try container.decode(SimulatorTabDeviceParams.self, forKey: key))
        case "slots.subscribe": .slotsSubscribe
        case "slots.unsubscribe": .slotsUnsubscribe
        case "slots.prioritize": .slotsPrioritize(try container.decode(SlotPrioritizeParams.self, forKey: key))
        case "slots.cancel": .slotsCancel(try container.decode(SlotCancelParams.self, forKey: key))
        case "slots.follow": .slotsFollow(try container.decode(SlotFollowParams.self, forKey: key))
        case "slots.unfollow": .slotsUnfollow(try container.decode(SlotFollowParams.self, forKey: key))
        case "slots.timelines": .slotsTimelines
        case "slots.simulatorSamples": .slotsSimulatorSamples(try container.decode(SlotSimulatorParams.self, forKey: key))
        case "slots.simulatorShutdown": .slotsSimulatorShutdown(try container.decode(SlotSimulatorParams.self, forKey: key))
        case "slots.simulatorKeep": .slotsSimulatorKeep(try container.decode(SlotSimulatorKeepParams.self, forKey: key))
        case "slots.simulatorScreenshot": .slotsSimulatorScreenshot(try container.decode(SlotSimulatorParams.self, forKey: key))
        case "simulator.keep": .simulatorKeep(try container.decode(SimulatorKeepParams.self, forKey: key))
        case "simulator.setSound": .simulatorSetSound(try container.decode(SimulatorSoundParams.self, forKey: key))
        case "simulator.notes.list": .simulatorNotesList(try container.decode(SimulatorNotesTarget.self, forKey: key))
        case "simulator.notes.add": .simulatorNotesAdd(try container.decode(SimulatorNoteAddParams.self, forKey: key))
        case "simulator.notes.edit": .simulatorNotesEdit(try container.decode(SimulatorNoteEditParams.self, forKey: key))
        case "simulator.notes.remove": .simulatorNotesRemove(try container.decode(SimulatorNoteTarget.self, forKey: key))
        case "simulator.notes.clear": .simulatorNotesClear(try container.decode(SimulatorNotesTarget.self, forKey: key))
        case "simulator.notes.setAgent": .simulatorNotesSetAgent(try container.decode(SimulatorNoteAgentParams.self, forKey: key))
        case "simulator.notes.send": .simulatorNotesSend(try container.decode(SimulatorNoteSendParams.self, forKey: key))
        case "simulator.services": .simulatorServices(try container.decode(SimulatorServicesParams.self, forKey: key))
        case "project.simulatorServices": .projectSimulatorServices(try container.decode(ProjectSimulatorServicesParams.self, forKey: key))
        case "project.settings": .projectSettings(try container.decode(ProjectSettingsParams.self, forKey: key))
        case "project.testSetup": .projectTestSetup(try container.decode(SessionTarget.self, forKey: key))
        case "project.recordSetup": .projectRecordSetup(try container.decode(RecordSetupParams.self, forKey: key))
        case "sub": .sub(try container.decode(Topic.self, forKey: key))
        case "unsub": .unsub(try container.decode(Topic.self, forKey: key))
        default: throw UnknownRequestMethod(method: method)
        }
    }
}

public enum Response: Sendable, Equatable {
    case welcome(Welcome)
    case project(Project)
    /// `project.remove`'s answer. Added in 42.
    case projectRemoved(ProjectRemoval)
    /// `sidebar.apply`'s answer: the effective layout now in force. Added in 66 (#304).
    case sidebarLayout(SidebarLayout)
    /// `account.setDefault`'s answer: the default account now in force. Added in 33.
    case defaultAccount(DefaultAccount)
    case projectTrust(ProjectTrustStatus)
    /// `project.trustFile`'s answer. Added in 115 (#744).
    case trustFile(TrustFile)
    case session(Session)
    /// `session.create`'s answer. Added in 37.
    case sessionCreated(SessionCreated)
    /// `session.plan`'s answer: the plan as stored. Added in 152 (#1069).
    case spawnPlan(SpawnPlan)
    /// `session.spawn`'s answer while the person decides. Added in 152 (#1069).
    case spawnPending(SpawnPending)
    /// `session.requestProject`'s answer. Added in 279 (#1732).
    case projectRequested(ProjectRequested)
    /// `session.list`'s answer. Added in 126 (#701).
    case sessionDigests(SessionDigests)
    /// `session.send`'s answer. Added in 126 (#701).
    case sessionSent(SessionSent)
    /// `agent.setSettings`'s answer: the agent with its new settings (and what it runs with once they were applied). Added in 24.
    case agent(Agent)
    case workspacePreview(WorkspacePreview)
    /// `project.branches`'s answer. Added in 37.
    case branches(ProjectBranches)
    /// `project.iconImage`'s answer. Added in 52 (#133).
    case projectIconImage(ProjectIconImage)
    /// `project.importIcon`'s answer. Added in 52 (#133).
    case projectIconImported(ImportProjectIconResult)
    /// `project.iconCandidates`'s answer. Added in 52 (#133).
    case projectIconCandidates(ProjectIconCandidates)
    /// `project.emptyWorktreePool`'s answer. Added in 103 (#750).
    case worktreePool(WorktreePoolCounts)
    /// `agent.compact`'s answer. Added in 119 (#905).
    case agentCompact(AgentCompactResult)
    /// `disk.usage`'s answer. Added in 109 (#804).
    case diskUsage(DiskUsage)
    /// `disk.skipped`'s answer. Added in 273 (#1734).
    case diskSkipped(DiskSkipped)
    /// `disk.reclaim`'s answer. Added in 109 (#804).
    case diskReclaim(DiskReclaimResult)
    /// host.browse's answer. Added in 42 (#208).
    case hostDirectory(HostDirectory)
    /// host.checkDestination's answer. Added in 269 (#1725).
    case hostDestination(HostDestination)
    /// host.repositories' answer. Added in 278 (#1727).
    case hostRepositories(HostRepositories)
    /// host.usedRepositories' answer. Added in 280 (#1728).
    case hostUsedRepositories(HostUsedRepositories)
    case projectSetupTest(ProjectSetupTest)
    /// project.clone's answer. Added in 275 (#1726).
    case projectClone(ProjectClone)
    /// `link.preview`'s answer. Added in 43 (#228).
    case linkPreview(LinkPreview)
    /// `browser.open`'s answer: the tab opened or reused. Added in 46 (#255).
    case browserTab(BrowserTabID)
    case browserNotes(BrowserNotes)
    case browserNote(PromptNote)
    case browserNoteFound(BrowserNoteFound)
    case simulatorNotes(SimulatorNotes)
    case simulatorNote(PromptNote)
    case browserSleepPicture(BrowserSleepPicture)
    case browserFound(BrowserFound)
    /// Added in 266 (#1704).
    case toolResults(AgentToolResults)
    /// `simulator.list`'s answer. Added in 60 (#24).
    case simulators([SimulatorDevice])
    /// `simulator.ensure`'s answer. Added in 145 (#1017).
    case simulatorDevice(SimulatorDevice)
    /// `simulator.screenshot`'s answer. Added in 60 (#24).
    case simulatorScreenshot(SimulatorScreenshot)
    /// `simulator.frameImage`'s answer. Added in 74 (#351).
    case simulatorFrameImage(SimulatorFrameImage)
    /// `simulator.rotate`'s answer when it named a direction or orientation. Added in 178 (#1286).
    case simulatorRotated(SimulatorRotated)
    /// `simulator.keep`'s answer. Added in 182 (#1306).
    case simulatorKept(SimulatorKept)
    /// `simulator.services`' answer. Added in 185 (#1322).
    case simulatorServices(SimulatorServicesState)
    /// `simulator.screenshot.read`'s answer. Added in 77 (#312).
    case simulatorScreenshotChunk(SimulatorScreenshotChunk)
    /// `simulator.attach`'s answer. Added in 64 (#289).
    case simulatorAttached(SimulatorAttached)
    /// `simulator.openTab`'s answer: the opened tab. Added in 67 (#290).
    case simulatorTab(SimulatorTabID)
    /// `simulator.uiTree`'s answer. Added in 68 (#291).
    case simulatorUITree(SimulatorUITree)
    /// browser.geometry's answer: the viewport the host applied. Added in 69 (#319).
    case browserViewport(BrowserViewport)
    /// browser.media.attach's answer. Added in 74 (#317).
    case browserMedia(BrowserMediaAttached)
    /// A remote copy/cut's answer: the page's selection. Added in 74 (#317).
    case browserSelection(BrowserSelection)
    /// `browser.cdp`'s answer (#318, 76).
    case browserCdp(BrowserCdpResult)
    /// `browserSites.list`'s answer: the project's grants (#321, 77).
    case browserSiteGrants(BrowserSiteGrantList)
    /// The request was accepted; its effects arrive as events.
    case accepted
    case conversation(ConversationSnapshot)
    case history(AgentHistoryPage)
    case historySearch(HistorySearchResults)
    /// `history.read`'s answer. Added in 164 (#1150).
    case historyRead(HistoryReadPage)
    /// `xcode.list`'s answer: the host's installed Xcodes, newest first. Added in 151 (#1066).
    case xcodes(XcodeList)
    case taskOutput(TaskOutput)
    /// `agent.queueTake`'s answer: the text of the prompt taken out of the queue. Added in 33.
    case queueTaken(QueueTaken)
    /// `attachment.begin`'s answer. Added in 53 (#130).
    case attachmentUpload(AttachmentUpload)
    /// `attachment.finish`'s answer: what the store holds. Added in 53 (#130).
    case attachment(AttachmentInfo)
    /// `attachment.read`'s answer. Added in 53 (#130).
    case attachmentData(AttachmentData)
    case terminal(TerminalInfo)
    case terminalStream(TerminalSubscription)
    case diffSummary(DiffSummary)
    case diffFile(DiffFile)
    /// diff.blob's answer. Added in 165 (#1153).
    case diffBlob(DiffBlob)
    /// files.list's answer. Added in 48 (#226).
    case fileListing(FileListing)
    /// files.read's answer. Added in 48 (#226).
    case fileContent(FileContent)
    /// files.search's answer. Added in 48 (#226).
    case fileSearch(FileSearchResult)
    /// files.readRange's answer. Added in 86 (#474).
    case fileChunk(FileChunk)
    /// Added in 167 (#1168).
    case editorOpened(EditorOpened)
    /// Added in 167 (#1168).
    case editorEdited(EditorEdited)
    /// editor.selection's answer. Added in 171 (#1174).
    case editorSelections(EditorSelections)
    /// preview.open's answer: the tab showing the file. Added in 88 (#475).
    case previewTab(PreviewTab)
    /// `panel.open`'s answer. Added in 202 (#1416).
    case panelTab(PanelTab)
    /// `panel.view`'s answer. Added in 202 (#1416).
    case panelView(PanelView)
    /// `panel.act`'s answer once the click's work is done: what only the clicking client can do. Added in 207 (#1424).
    case panelActed(PanelActed)
    /// `panel.list`'s answer. Added in 209 (#1426).
    case panels([PanelInfo])
    /// `panel.check`'s answer. Added in 209 (#1426).
    case panelChecked(PanelCheckResult)
    /// Added in 224 (#1430): `panel.compare`.
    case panelComparison(PanelComparison)
    /// `panel.choices`' answer. Added in 238 (#1569).
    case panelChoices(PanelChoices)
    /// `panel.image`'s answer. Added in 259 (#1663).
    case panelImage(PanelImage)
    /// Added in 235 (#1591).
    case mergeQueueTicket(MergeQueueTicket)
    case mergeQueueLog(MergeQueueLog)
    case accounts([Account])
    case account(Account)
    /// `account.login`'s answer: Claude's sign-in link (http or https), for the client to open.
    case accountLoginURL(String)
    /// `pairing.approve`/`pairing.deny` echo the pairing request.
    case pairing(PairingInfo)
    case devices([Device])
    /// `push.test`'s answer (162, #1131): one result per device it was for.
    case pushTest([PushTestResult])
    case remoteStatus(RemoteStatus)
    case remoteInterfaces([RemoteInterface])
    /// `invitation.create`'s answer: the open invitation.
    case invitation(Invitation)
    /// `host.checkAccess`'s answer: the host's Full Disk Access state now. Added in 44 (#243).
    case hostAccess(HostAccess)
    case vmImage(VMImageState)
    /// `providers.check`'s answer: every registered provider's info after the check. Added in 85 (#457).
    case providers([ProviderInfo])
    /// `slots.subscribe`'s answer: the queue now. Added in 46 (#192).
    case slotSnapshot(SlotSnapshot)
    /// `slots.follow`'s answer: the job's timeline so far. Added in 99 (#706).
    case slotTimeline(SlotTimelineSnapshot)
    /// `slots.timelines`' answer, newest first. Added in 99 (#706).
    case slotTimelines([SlotTimelineSummary])
    /// `slots.simulatorSamples`' answer, oldest first. Added in 180 (#1304).
    case slotSimulatorSamples([SlotTimelineSample])
    /// `slots.simulatorScreenshot`'s answer. Added in 183 (#1308).
    case slotSimulatorScreenshot(SlotSimulatorScreenshot)
    case failure(ProtocolError)

    func encodeSuccess<K: CodingKey>(into container: inout KeyedEncodingContainer<K>, kindKey: K, valueKey: K) throws {
        /// One result: its kind string, then its value.
        func put(_ kind: String, _ value: some Encodable) throws {
            try container.encode(kind, forKey: kindKey)
            try container.encode(value, forKey: valueKey)
        }
        switch self {
        case .welcome(let value): try put("welcome", value)
        case .project(let value): try put("project", value)
        case .projectRemoved(let value): try put("projectRemoved", value)
        case .sidebarLayout(let value): try put("sidebarLayout", value)
        case .defaultAccount(let value): try put("defaultAccount", value)
        case .projectTrust(let value): try put("projectTrust", value)
        case .trustFile(let value): try put("trustFile", value)
        case .session(let value): try put("session", value)
        case .sessionCreated(let value): try put("sessionCreated", value)
        case .spawnPlan(let value): try put("spawnPlan", value)
        case .spawnPending(let value): try put("spawnPending", value)
        case .projectRequested(let value): try put("projectRequested", value)
        case .sessionDigests(let value): try put("sessionDigests", value)
        case .sessionSent(let value): try put("sessionSent", value)
        case .agent(let value): try put("agent", value)
        case .workspacePreview(let value): try put("workspacePreview", value)
        case .branches(let value): try put("branches", value)
        case .projectIconImage(let value): try put("projectIconImage", value)
        case .projectIconImported(let value): try put("projectIconImported", value)
        case .projectIconCandidates(let value): try put("projectIconCandidates", value)
        case .worktreePool(let value): try put("worktreePool", value)
        case .agentCompact(let value): try put("agentCompact", value)
        case .diskUsage(let value): try put("diskUsage", value)
        case .diskSkipped(let value): try put("diskSkipped", value)
        case .diskReclaim(let value): try put("diskReclaim", value)
        case .hostDirectory(let value): try put("hostDirectory", value)
        case .hostDestination(let value): try put("hostDestination", value)
        case .hostRepositories(let value): try put("hostRepositories", value)
        case .hostUsedRepositories(let value): try put("hostUsedRepositories", value)
        case .projectSetupTest(let value): try put("projectSetupTest", value)
        case .projectClone(let value): try put("projectClone", value)
        case .linkPreview(let value): try put("linkPreview", value)
        case .browserTab(let value): try put("browserTab", value)
        case .browserNotes(let value): try put("browserNotes", value)
        case .browserNote(let value): try put("browserNote", value)
        case .browserNoteFound(let value): try put("browserNoteFound", value)
        case .simulatorNotes(let value): try put("simulatorNotes", value)
        case .simulatorNote(let value): try put("simulatorNote", value)
        case .browserSleepPicture(let value): try put("browserSleepPicture", value)
        case .browserFound(let value): try put("browserFound", value)
        case .toolResults(let value): try put("toolResults", value)
        case .simulators(let value): try put("simulators", value)
        case .simulatorDevice(let value): try put("simulatorDevice", value)
        case .simulatorScreenshot(let value): try put("simulatorScreenshot", value)
        case .simulatorFrameImage(let value): try put("simulatorFrameImage", value)
        case .simulatorRotated(let value): try put("simulatorRotated", value)
        case .simulatorKept(let value): try put("simulatorKept", value)
        case .simulatorServices(let value): try put("simulatorServices", value)
        case .simulatorScreenshotChunk(let value): try put("simulatorScreenshotChunk", value)
        case .simulatorAttached(let value): try put("simulatorAttached", value)
        case .simulatorTab(let value): try put("simulatorTab", value)
        case .simulatorUITree(let value): try put("simulatorUITree", value)
        case .browserViewport(let value): try put("browserViewport", value)
        case .browserMedia(let value): try put("browserMedia", value)
        case .browserSelection(let value): try put("browserSelection", value)
        case .browserCdp(let value): try put("browserCdp", value)
        case .browserSiteGrants(let value): try put("browserSiteGrants", value)
        case .accepted:
            try container.encode("accepted", forKey: kindKey)
        case .conversation(let value): try put("conversation", value)
        case .history(let value): try put("history", value)
        case .historySearch(let value): try put("historySearch", value)
        case .historyRead(let value): try put("historyRead", value)
        case .xcodes(let value): try put("xcodes", value)
        case .taskOutput(let value): try put("taskOutput", value)
        case .queueTaken(let value): try put("queueTaken", value)
        case .attachmentUpload(let value): try put("attachmentUpload", value)
        case .attachment(let value): try put("attachment", value)
        case .attachmentData(let value): try put("attachmentData", value)
        case .terminal(let value): try put("terminal", value)
        case .terminalStream(let value): try put("terminalStream", value)
        case .diffSummary(let value): try put("diffSummary", value)
        case .diffFile(let value): try put("diffFile", value)
        case .diffBlob(let value): try put("diffBlob", value)
        case .fileListing(let value): try put("fileListing", value)
        case .fileContent(let value): try put("fileContent", value)
        case .fileSearch(let value): try put("fileSearch", value)
        case .fileChunk(let value): try put("fileChunk", value)
        case .editorOpened(let value): try put("editorOpened", value)
        case .editorEdited(let value): try put("editorEdited", value)
        case .editorSelections(let value): try put("editorSelections", value)
        case .previewTab(let value): try put("previewTab", value)
        case .panelTab(let value): try put("panelTab", value)
        case .panelView(let value): try put("panelView", value)
        case .panelActed(let value): try put("panelActed", value)
        case .panels(let value): try put("panels", value)
        case .panelChecked(let value): try put("panelChecked", value)
        case .panelComparison(let value): try put("panelComparison", value)
        case .panelChoices(let value): try put("panelChoices", value)
        case .panelImage(let value): try put("panelImage", value)
        case .mergeQueueTicket(let value): try put("mergeQueueTicket", value)
        case .mergeQueueLog(let value): try put("mergeQueueLog", value)
        case .accounts(let value): try put("accounts", value)
        case .account(let value): try put("account", value)
        case .accountLoginURL(let value): try put("accountLoginURL", value)
        case .pairing(let value): try put("pairing", value)
        case .devices(let value): try put("devices", value)
        case .pushTest(let value): try put("pushTest", value)
        case .remoteStatus(let value): try put("remoteStatus", value)
        case .remoteInterfaces(let value): try put("remoteInterfaces", value)
        case .invitation(let value): try put("invitation", value)
        case .hostAccess(let value): try put("hostAccess", value)
        case .vmImage(let value): try put("vmImage", value)
        case .providers(let value): try put("providers", value)
        case .slotSnapshot(let value): try put("slotSnapshot", value)
        case .slotTimeline(let value): try put("slotTimeline", value)
        case .slotTimelines(let value): try put("slotTimelines", value)
        case .slotSimulatorSamples(let value): try put("slotSimulatorSamples", value)
        case .slotSimulatorScreenshot(let value): try put("slotSimulatorScreenshot", value)
        case .failure:
            preconditionFailure("failures are encoded as errors, not results")
        }
    }

    static func decodeSuccess<K: CodingKey>(kind: String, from container: KeyedDecodingContainer<K>, key: K) throws -> Response {
        switch kind {
        case "welcome": .welcome(try container.decode(Welcome.self, forKey: key))
        case "project": .project(try container.decode(Project.self, forKey: key))
        case "projectRemoved": .projectRemoved(try container.decode(ProjectRemoval.self, forKey: key))
        case "sidebarLayout": .sidebarLayout(try container.decode(SidebarLayout.self, forKey: key))
        case "defaultAccount": .defaultAccount(try container.decode(DefaultAccount.self, forKey: key))
        case "projectTrust": .projectTrust(try container.decode(ProjectTrustStatus.self, forKey: key))
        case "trustFile": .trustFile(try container.decode(TrustFile.self, forKey: key))
        case "session": .session(try container.decode(Session.self, forKey: key))
        case "sessionCreated": .sessionCreated(try container.decode(SessionCreated.self, forKey: key))
        case "spawnPlan": .spawnPlan(try container.decode(SpawnPlan.self, forKey: key))
        case "spawnPending": .spawnPending(try container.decode(SpawnPending.self, forKey: key))
        case "projectRequested": .projectRequested(try container.decode(ProjectRequested.self, forKey: key))
        case "sessionDigests": .sessionDigests(try container.decode(SessionDigests.self, forKey: key))
        case "sessionSent": .sessionSent(try container.decode(SessionSent.self, forKey: key))
        case "agent": .agent(try container.decode(Agent.self, forKey: key))
        case "workspacePreview": .workspacePreview(try container.decode(WorkspacePreview.self, forKey: key))
        case "branches": .branches(try container.decode(ProjectBranches.self, forKey: key))
        case "projectIconImage": .projectIconImage(try container.decode(ProjectIconImage.self, forKey: key))
        case "projectIconImported": .projectIconImported(try container.decode(ImportProjectIconResult.self, forKey: key))
        case "projectIconCandidates": .projectIconCandidates(try container.decode(ProjectIconCandidates.self, forKey: key))
        case "worktreePool": .worktreePool(try container.decode(WorktreePoolCounts.self, forKey: key))
        case "agentCompact": .agentCompact(try container.decode(AgentCompactResult.self, forKey: key))
        case "diskUsage": .diskUsage(try container.decode(DiskUsage.self, forKey: key))
        case "diskSkipped": .diskSkipped(try container.decode(DiskSkipped.self, forKey: key))
        case "diskReclaim": .diskReclaim(try container.decode(DiskReclaimResult.self, forKey: key))
        case "hostDirectory": .hostDirectory(try container.decode(HostDirectory.self, forKey: key))
        case "hostDestination": .hostDestination(try container.decode(HostDestination.self, forKey: key))
        case "hostRepositories": .hostRepositories(try container.decode(HostRepositories.self, forKey: key))
        case "hostUsedRepositories": .hostUsedRepositories(try container.decode(HostUsedRepositories.self, forKey: key))
        case "projectSetupTest": .projectSetupTest(try container.decode(ProjectSetupTest.self, forKey: key))
        case "projectClone": .projectClone(try container.decode(ProjectClone.self, forKey: key))
        case "linkPreview": .linkPreview(try container.decode(LinkPreview.self, forKey: key))
        case "browserTab": .browserTab(try container.decode(BrowserTabID.self, forKey: key))
        case "browserNotes": .browserNotes(try container.decode(BrowserNotes.self, forKey: key))
        case "browserNote": .browserNote(try container.decode(PromptNote.self, forKey: key))
        case "browserNoteFound": .browserNoteFound(try container.decode(BrowserNoteFound.self, forKey: key))
        case "simulatorNotes": .simulatorNotes(try container.decode(SimulatorNotes.self, forKey: key))
        case "simulatorNote": .simulatorNote(try container.decode(PromptNote.self, forKey: key))
        case "browserSleepPicture": .browserSleepPicture(try container.decode(BrowserSleepPicture.self, forKey: key))
        case "browserFound": .browserFound(try container.decode(BrowserFound.self, forKey: key))
        case "toolResults": .toolResults(try container.decode(AgentToolResults.self, forKey: key))
        case "simulators": .simulators(try container.decode([SimulatorDevice].self, forKey: key))
        case "simulatorDevice": .simulatorDevice(try container.decode(SimulatorDevice.self, forKey: key))
        case "simulatorScreenshot": .simulatorScreenshot(try container.decode(SimulatorScreenshot.self, forKey: key))
        case "simulatorFrameImage": .simulatorFrameImage(try container.decode(SimulatorFrameImage.self, forKey: key))
        case "simulatorRotated": .simulatorRotated(try container.decode(SimulatorRotated.self, forKey: key))
        case "simulatorKept": .simulatorKept(try container.decode(SimulatorKept.self, forKey: key))
        case "simulatorServices": .simulatorServices(try container.decode(SimulatorServicesState.self, forKey: key))
        case "simulatorScreenshotChunk": .simulatorScreenshotChunk(try container.decode(SimulatorScreenshotChunk.self, forKey: key))
        case "simulatorAttached": .simulatorAttached(try container.decode(SimulatorAttached.self, forKey: key))
        case "simulatorTab": .simulatorTab(try container.decode(SimulatorTabID.self, forKey: key))
        case "simulatorUITree": .simulatorUITree(try container.decode(SimulatorUITree.self, forKey: key))
        case "browserViewport": .browserViewport(try container.decode(BrowserViewport.self, forKey: key))
        case "browserMedia": .browserMedia(try container.decode(BrowserMediaAttached.self, forKey: key))
        case "browserSelection": .browserSelection(try container.decode(BrowserSelection.self, forKey: key))
        case "browserCdp": .browserCdp(try container.decode(BrowserCdpResult.self, forKey: key))
        case "browserSiteGrants": .browserSiteGrants(try container.decode(BrowserSiteGrantList.self, forKey: key))
        case "accepted": .accepted
        case "conversation": .conversation(try container.decode(ConversationSnapshot.self, forKey: key))
        case "history": .history(try container.decode(AgentHistoryPage.self, forKey: key))
        case "historySearch": .historySearch(try container.decode(HistorySearchResults.self, forKey: key))
        case "historyRead": .historyRead(try container.decode(HistoryReadPage.self, forKey: key))
        case "xcodes": .xcodes(try container.decode(XcodeList.self, forKey: key))
        case "taskOutput": .taskOutput(try container.decode(TaskOutput.self, forKey: key))
        case "queueTaken": .queueTaken(try container.decode(QueueTaken.self, forKey: key))
        case "attachmentUpload": .attachmentUpload(try container.decode(AttachmentUpload.self, forKey: key))
        case "attachment": .attachment(try container.decode(AttachmentInfo.self, forKey: key))
        case "attachmentData": .attachmentData(try container.decode(AttachmentData.self, forKey: key))
        case "terminal": .terminal(try container.decode(TerminalInfo.self, forKey: key))
        case "terminalStream": .terminalStream(try container.decode(TerminalSubscription.self, forKey: key))
        case "diffSummary": .diffSummary(try container.decode(DiffSummary.self, forKey: key))
        case "diffFile": .diffFile(try container.decode(DiffFile.self, forKey: key))
        case "diffBlob": .diffBlob(try container.decode(DiffBlob.self, forKey: key))
        case "fileListing": .fileListing(try container.decode(FileListing.self, forKey: key))
        case "fileContent": .fileContent(try container.decode(FileContent.self, forKey: key))
        case "fileSearch": .fileSearch(try container.decode(FileSearchResult.self, forKey: key))
        case "fileChunk": .fileChunk(try container.decode(FileChunk.self, forKey: key))
        case "editorOpened": .editorOpened(try container.decode(EditorOpened.self, forKey: key))
        case "editorEdited": .editorEdited(try container.decode(EditorEdited.self, forKey: key))
        case "editorSelections": .editorSelections(try container.decode(EditorSelections.self, forKey: key))
        case "previewTab": .previewTab(try container.decode(PreviewTab.self, forKey: key))
        case "panelTab": .panelTab(try container.decode(PanelTab.self, forKey: key))
        case "panelView": .panelView(try container.decode(PanelView.self, forKey: key))
        case "panelActed": .panelActed(try container.decode(PanelActed.self, forKey: key))
        case "panels": .panels(try container.decode([PanelInfo].self, forKey: key))
        case "panelChecked": .panelChecked(try container.decode(PanelCheckResult.self, forKey: key))
        case "panelComparison": .panelComparison(try container.decode(PanelComparison.self, forKey: key))
        case "panelChoices": .panelChoices(try container.decode(PanelChoices.self, forKey: key))
        case "panelImage": .panelImage(try container.decode(PanelImage.self, forKey: key))
        case "mergeQueueTicket": .mergeQueueTicket(try container.decode(MergeQueueTicket.self, forKey: key))
        case "mergeQueueLog": .mergeQueueLog(try container.decode(MergeQueueLog.self, forKey: key))
        case "accounts": .accounts(try container.decode([Account].self, forKey: key))
        case "account": .account(try container.decode(Account.self, forKey: key))
        case "accountLoginURL": .accountLoginURL(try container.decode(String.self, forKey: key))
        case "pairing": .pairing(try container.decode(PairingInfo.self, forKey: key))
        case "devices": .devices(try container.decode([Device].self, forKey: key))
        case "pushTest": .pushTest(try container.decode([PushTestResult].self, forKey: key))
        case "remoteStatus": .remoteStatus(try container.decode(RemoteStatus.self, forKey: key))
        case "remoteInterfaces": .remoteInterfaces(try container.decode([RemoteInterface].self, forKey: key))
        case "invitation": .invitation(try container.decode(Invitation.self, forKey: key))
        case "hostAccess": .hostAccess(try container.decode(HostAccess.self, forKey: key))
        case "vmImage": .vmImage(try container.decode(VMImageState.self, forKey: key))
        case "providers": .providers(try container.decode([ProviderInfo].self, forKey: key))
        case "slotSnapshot": .slotSnapshot(try container.decode(SlotSnapshot.self, forKey: key))
        case "slotTimeline": .slotTimeline(try container.decode(SlotTimelineSnapshot.self, forKey: key))
        case "slotTimelines": .slotTimelines(try container.decode([SlotTimelineSummary].self, forKey: key))
        case "slotSimulatorScreenshot": .slotSimulatorScreenshot(try container.decode(SlotSimulatorScreenshot.self, forKey: key))
        case "slotSimulatorSamples": .slotSimulatorSamples(try container.decode([LossyElement<SlotTimelineSample>].self, forKey: key).compactMap(\.value))
        default: throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Unknown result kind \(kind)")
        }
    }
}

public enum Event: Sendable, Equatable {
    case projectUpserted(Project)
    /// The project and its sessions are gone (`project.remove`). Added in 42.
    case projectRemoved(ProjectRemoved)
    /// The full effective sidebar layout, sent whenever it changes. Added in 66 (#304).
    case sidebar(SidebarLayout)
    /// The host-wide default account (nil is the Default account), sent whenever it changes. Added in 33.
    case accountsDefault(DefaultAccount)
    case sessionUpserted(Session)
    /// A session shown as `.creating` is gone: its workspace couldn't be made (#667). Added in 100.
    case sessionRemoved(SessionRemoved)
    /// One agent's context usage (#630): applied to that agent, never a whole-session upsert. Added in 101.
    case agentContext(AgentContext)
    /// The full account list, sent whenever any account changes.
    case accountsUpdated([Account])
    /// Every account's latest usage windows (host-wide, keyed by account id). Carries no state.
    case usageUpdated([AccountID: AccountUsage])
    /// The models one provider offers on this host (wire `{provider, models}` since 39). Carries no state.
    case modelCatalogUpdated(provider: ProviderID, models: [ModelInfo])
    /// One provider's host slash commands (wire `{provider, names, details?}` since 53, `{provider, names}` since 39). Carries no state. Added in 35.
    case slashCommandsUpdated(provider: ProviderID, names: [String], details: [SlashCommandDetail] = [])
    /// One provider's slash command usage on this host (`Snapshot.slashCommandUsage`), pushed whenever a run is recorded.
    /// Carries state: a client replaces that provider's map with it. Added in 112 (#824).
    case slashCommandUsageUpdated(provider: ProviderID, usage: [String: SlashCommandUse])
    /// The host's providers (`Snapshot.providers`), re-sent whenever one's availability changes. Added in 39.
    case providersUpdated([ProviderInfo])
    /// A browser sign-in asked for the code from the sign-in page to be pasted (`account.loginSubmitCode`). Carries no state.
    case accountLoginNeedsCode(AccountTarget)
    /// A browser sign-in that handed out its link ended (see `AccountLoginResult`). Carries no state.
    case accountLoginResult(AccountLoginResult)
    /// A new device asked to pair (shown to the person on the Mac). Carries no state.
    case pairingRequested(PairingInfo)
    /// A pairing ended. Carries no state.
    case pairingResult(PairingResult)
    /// The full paired-device list, sent whenever it changes.
    case devicesUpdated([Device])
    /// The remote status, pushed whenever it changes (connections, configuration, pairing, invitation). Carries no state.
    /// Carries `pendingPairing` and `invitation`; every connection gets it (a paired device has full authority over pairing and invitations).
    case remoteStatusUpdated(RemoteStatus)
    /// An invitation ended (see `InvitationResult`). Carries no state.
    case invitationResult(InvitationResult)
    /// A requested shutdown is about to run (`daemon.shutdown`). Carries no state; local connections only. Added in 36.
    case daemonStopping(DaemonStopping)
    /// The drain (`Snapshot.drain`) started, changed or ended (`drain` nil). Carries state: a client replaces its
    /// `Snapshot.drain` with it. Every connection gets it. Added in 89 (#494).
    case daemonDrain(DaemonDrainEvent)
    /// The host's Full Disk Access state, pushed when it changes (the daemon re-probes on `host.checkAccess` and on every hello). Carries no state. Added in 44 (#243).
    case hostAccessUpdated(HostAccess)
    /// The VM images or their setup changed (#1045). Full replacement. Added in 150.
    case vmImageUpdated(VMImageState)
    /// A clone started, moved on or ended (#1726). Full replacement. Added in 275.
    case projectClones(ProjectClones)
    /// The host's settings (`Snapshot.hostSettings`), pushed whenever they change (a `host.setSetting`, or a re-resolve on a non-tool hello). Carries
    /// state: the whole new value, which a client applies to its `Snapshot.hostSettings`. Added in 65 (#212).
    case hostSettingsUpdated(HostSettings)
    /// One browser tab's full state (persisted + live), pushed whenever its live state changes; newest wins per tab.
    /// `contextID` only to local, non-tool connections. Added in 69 (#319).
    case browserTabState(BrowserTabState)
    /// A tab's unsent notes changed (#1644). Remote connections need the session's topic; tools never get it.
    case browserNotes(BrowserNotes)
    /// A simulator tab's unsent notes (#1648), to its session's viewers. Added in 252.
    case simulatorNotes(SimulatorNotes)
    /// The browser host's cursor, caret or unhandled command-key for one tab's viewer. Carries no state; local, non-tool
    /// connections only. Added in 71 (#323).
    case browserViewer(BrowserViewerEvent)
    /// Where an agent acts on a page (#1682).
    case browserAgentPointer(BrowserAgentPointerEvent)
    /// A person clicked in Percolator's section of an issue page: only to the connection that clicked. Added in 268 (#1707).
    case browserSectionAction(BrowserSectionAction)
    /// An agent's browser tool needs the person's approval for a site; shown until `browserApprovalResolved`. Added in 77 (#321).
    case browserApprovalRequested(BrowserApprovalRequest)
    /// The approval with this request id was answered, cancelled or timed out; clients drop it. Added in 77 (#321).
    case browserApprovalResolved(String)
    /// A tab of a session was revealed (`layout.reveal`): windows showing the session select it. Carries no state. Added in 81 (#67).
    case layoutRevealed(LayoutRevealParams)
    /// A person-only request from a client that isn't the person waits for the person's answer; shown until
    /// `personApprovalResolved`. Added in 87 (#488, ADR 0005).
    case personApprovalRequested(PersonApprovalRequest)
    /// Shim (ADR 0062): only a daemon from before it holds messages; never sent. Added in 126 (#701).
    case heldMessageHeld(HeldSessionMessage)
    /// Shim (ADR 0062), as `heldMessageHeld`; never sent. Added in 126 (#701).
    case heldMessageResolved(String)
    /// The person approval with this id was answered, expired or its asker disconnected; clients drop it. Added in 87.
    case personApprovalResolved(String)
    /// The low-space monitor reclaimed on a volume, or it stays low with nothing left to free; once per episode. Carries no
    /// state. Added in 106 (#803).
    case diskLowSpace(DiskLowSpace)
    /// The volumes below `disk.lowSpace` now (`Snapshot.lowSpaceVolumes`), sent when that changes at a check. Carries
    /// state: a client replaces its list. Added in 113 (#806).
    case diskLowSpaceState(DiskLowSpaceState)
    /// A booted simulator has kept half the host's cores busy for minutes; once per episode. Carries no state
    /// (`BootedSimulator.highCPUSince` does). Added in 229 (#1573).
    case simulatorHighCPU(SimulatorHighCPU)
    /// A project's merge queue changed. Full replacement of its entry in `Snapshot.mergeQueues`. Added in 235 (#1591).
    case mergeQueueUpdated(ProjectMergeQueue)
    /// A `disk.usage` scan of a project advanced by one checkout. Added in 109 (#804).
    case diskUsageProgress(DiskUsageProgress)
    /// A panel tab's view changed (a run started, printed a tree or failed). Full replacement, newest wins per tab.
    /// Added in 202 (#1416).
    case panelView(PanelView)

    public var name: String {
        switch self {
        case .projectUpserted: "project.upserted"
        case .projectRemoved: "project.removed"
        case .sidebar: "sidebar"
        case .accountsDefault: "accounts.default"
        case .sessionUpserted: "session.upserted"
        case .sessionRemoved: "session.removed"
        case .agentContext: "agent.context"
        case .accountsUpdated: "accounts"
        case .usageUpdated: "usage"
        case .modelCatalogUpdated: "modelCatalog"
        case .slashCommandsUpdated: "slashCommands"
        case .slashCommandUsageUpdated: "slashCommandUsage"
        case .providersUpdated: "providers"
        case .accountLoginNeedsCode: "account.loginNeedsCode"
        case .accountLoginResult: "account.loginResult"
        case .pairingRequested: "pairing.requested"
        case .pairingResult: "pairing.result"
        case .devicesUpdated: "devices"
        case .remoteStatusUpdated: "remote.status"
        case .invitationResult: "invitation.result"
        case .daemonStopping: "daemon.stopping"
        case .daemonDrain: "daemon.drain"
        case .hostAccessUpdated: "host.access"
        case .vmImageUpdated: "vmImage.updated"
        case .projectClones: "project.clones"
        case .hostSettingsUpdated: "host.settings"
        case .browserTabState: "browser.tabState"
        case .browserNotes: "browser.notes"
        case .simulatorNotes: "simulator.notes"
        case .browserViewer: "browser.viewer"
        case .browserAgentPointer: "browser.agentPointer"
        case .browserSectionAction: "browser.sectionAction"
        case .browserApprovalRequested: "browser.approval"
        case .browserApprovalResolved: "browser.approval.resolved"
        case .layoutRevealed: "layout.revealed"
        case .personApprovalRequested: "person.approval"
        case .heldMessageHeld: "session.messageHeld"
        case .heldMessageResolved: "session.messageHeld.resolved"
        case .personApprovalResolved: "person.approval.resolved"
        case .diskLowSpace: "disk.lowSpace"
        case .diskLowSpaceState: "disk.lowSpaceState"
        case .simulatorHighCPU: "simulator.highCPU"
        case .mergeQueueUpdated: "mergeQueue.updated"
        case .diskUsageProgress: "disk.usageProgress"
        case .panelView: "panel.view"
        }
    }

    func encodePayload<K: CodingKey>(into container: inout KeyedEncodingContainer<K>, key: K) throws {
        switch self {
        case .projectUpserted(let project): try container.encode(project, forKey: key)
        case .projectRemoved(let removed): try container.encode(removed, forKey: key)
        case .sidebar(let layout): try container.encode(layout, forKey: key)
        case .accountsDefault(let value): try container.encode(value, forKey: key)
        case .sessionUpserted(let session): try container.encode(session, forKey: key)
        case .sessionRemoved(let removed): try container.encode(removed, forKey: key)
        case .agentContext(let context): try container.encode(context, forKey: key)
        case .accountsUpdated(let accounts): try container.encode(accounts, forKey: key)
        case .usageUpdated(let usage): try container.encode(usage, forKey: key)
        case .modelCatalogUpdated(let provider, let models): try container.encode(ProviderModels(provider: provider, models: models), forKey: key)
        case .slashCommandsUpdated(let provider, let names, let details):
            try container.encode(ProviderSlashCommands(provider: provider, names: names, details: details.isEmpty ? nil : details), forKey: key)
        case .slashCommandUsageUpdated(let provider, let usage):
            try container.encode(ProviderSlashCommandUsage(provider: provider, usage: usage), forKey: key)
        case .providersUpdated(let providers): try container.encode(providers, forKey: key)
        case .accountLoginNeedsCode(let target): try container.encode(target, forKey: key)
        case .accountLoginResult(let result): try container.encode(result, forKey: key)
        case .pairingRequested(let info): try container.encode(info, forKey: key)
        case .pairingResult(let result): try container.encode(result, forKey: key)
        case .devicesUpdated(let devices): try container.encode(devices, forKey: key)
        case .remoteStatusUpdated(let status): try container.encode(status, forKey: key)
        case .invitationResult(let result): try container.encode(result, forKey: key)
        case .daemonStopping(let notice): try container.encode(notice, forKey: key)
        case .daemonDrain(let event): try container.encode(event, forKey: key)
        case .hostAccessUpdated(let access): try container.encode(access, forKey: key)
        case .vmImageUpdated(let state): try container.encode(state, forKey: key)
        case .projectClones(let clones): try container.encode(clones, forKey: key)
        case .hostSettingsUpdated(let settings): try container.encode(settings, forKey: key)
        case .browserTabState(let state): try container.encode(state, forKey: key)
        case .browserNotes(let notes): try container.encode(notes, forKey: key)
        case .simulatorNotes(let notes): try container.encode(notes, forKey: key)
        case .browserViewer(let event): try container.encode(event, forKey: key)
        case .browserAgentPointer(let event): try container.encode(event, forKey: key)
        case .browserSectionAction(let action): try container.encode(action, forKey: key)
        case .browserApprovalRequested(let request): try container.encode(request, forKey: key)
        case .browserApprovalResolved(let id): try container.encode(id, forKey: key)
        case .layoutRevealed(let params): try container.encode(params, forKey: key)
        case .personApprovalRequested(let request): try container.encode(request, forKey: key)
        case .heldMessageHeld(let message): try container.encode(message, forKey: key)
        case .heldMessageResolved(let id): try container.encode(id, forKey: key)
        case .personApprovalResolved(let id): try container.encode(id, forKey: key)
        case .diskLowSpace(let report): try container.encode(report, forKey: key)
        case .diskLowSpaceState(let state): try container.encode(state, forKey: key)
        case .simulatorHighCPU(let report): try container.encode(report, forKey: key)
        case .mergeQueueUpdated(let queue): try container.encode(queue, forKey: key)
        case .diskUsageProgress(let progress): try container.encode(progress, forKey: key)
        case .panelView(let view): try container.encode(view, forKey: key)
        }
    }

    static func decode<K: CodingKey>(name: String, from container: KeyedDecodingContainer<K>, key: K) throws -> Event {
        switch name {
        case "project.upserted": .projectUpserted(try container.decode(Project.self, forKey: key))
        case "project.removed": .projectRemoved(try container.decode(ProjectRemoved.self, forKey: key))
        case "sidebar": .sidebar(try container.decode(SidebarLayout.self, forKey: key))
        case "accounts.default": .accountsDefault(try container.decode(DefaultAccount.self, forKey: key))
        case "session.upserted": .sessionUpserted(try container.decode(Session.self, forKey: key))
        case "session.removed": .sessionRemoved(try container.decode(SessionRemoved.self, forKey: key))
        case "agent.context": .agentContext(try container.decode(AgentContext.self, forKey: key))
        case "accounts": .accountsUpdated(try container.decode([Account].self, forKey: key))
        case "usage": .usageUpdated(try container.decode([AccountID: AccountUsage].self, forKey: key))
        case "modelCatalog": try container.decode(ProviderModels.self, forKey: key).event
        case "slashCommands": try container.decode(ProviderSlashCommands.self, forKey: key).event
        case "slashCommandUsage": try container.decode(ProviderSlashCommandUsage.self, forKey: key).event
        case "providers": .providersUpdated(try container.decode([ProviderInfo].self, forKey: key))
        case "account.loginNeedsCode": .accountLoginNeedsCode(try container.decode(AccountTarget.self, forKey: key))
        case "account.loginResult": .accountLoginResult(try container.decode(AccountLoginResult.self, forKey: key))
        case "pairing.requested": .pairingRequested(try container.decode(PairingInfo.self, forKey: key))
        case "pairing.result": .pairingResult(try container.decode(PairingResult.self, forKey: key))
        case "devices": .devicesUpdated(try container.decode([Device].self, forKey: key))
        case "remote.status": .remoteStatusUpdated(try container.decode(RemoteStatus.self, forKey: key))
        case "invitation.result": .invitationResult(try container.decode(InvitationResult.self, forKey: key))
        case "daemon.stopping": .daemonStopping(try container.decode(DaemonStopping.self, forKey: key))
        case "daemon.drain": .daemonDrain(try container.decode(DaemonDrainEvent.self, forKey: key))
        case "host.access": .hostAccessUpdated(try container.decode(HostAccess.self, forKey: key))
        case "vmImage.updated": .vmImageUpdated(try container.decode(VMImageState.self, forKey: key))
        case "project.clones": .projectClones(try container.decode(ProjectClones.self, forKey: key))
        case "host.settings": .hostSettingsUpdated(try container.decode(HostSettings.self, forKey: key))
        case "browser.tabState": .browserTabState(try container.decode(BrowserTabState.self, forKey: key))
        case "browser.notes": .browserNotes(try container.decode(BrowserNotes.self, forKey: key))
        case "simulator.notes": .simulatorNotes(try container.decode(SimulatorNotes.self, forKey: key))
        case "browser.viewer": .browserViewer(try container.decode(BrowserViewerEvent.self, forKey: key))
        case "browser.agentPointer": .browserAgentPointer(try container.decode(BrowserAgentPointerEvent.self, forKey: key))
        case "browser.sectionAction": .browserSectionAction(try container.decode(BrowserSectionAction.self, forKey: key))
        case "browser.approval": .browserApprovalRequested(try container.decode(BrowserApprovalRequest.self, forKey: key))
        case "browser.approval.resolved": .browserApprovalResolved(try container.decode(String.self, forKey: key))
        case "layout.revealed": .layoutRevealed(try container.decode(LayoutRevealParams.self, forKey: key))
        case "person.approval": .personApprovalRequested(try container.decode(PersonApprovalRequest.self, forKey: key))
        case "session.messageHeld": .heldMessageHeld(try container.decode(HeldSessionMessage.self, forKey: key))
        case "session.messageHeld.resolved": .heldMessageResolved(try container.decode(String.self, forKey: key))
        case "person.approval.resolved": .personApprovalResolved(try container.decode(String.self, forKey: key))
        case "disk.lowSpace": .diskLowSpace(try container.decode(DiskLowSpace.self, forKey: key))
        case "disk.lowSpaceState": .diskLowSpaceState(try container.decode(DiskLowSpaceState.self, forKey: key))
        case "simulator.highCPU": .simulatorHighCPU(try container.decode(SimulatorHighCPU.self, forKey: key))
        case "mergeQueue.updated": .mergeQueueUpdated(try container.decode(ProjectMergeQueue.self, forKey: key))
        case "disk.usageProgress": .diskUsageProgress(try container.decode(DiskUsageProgress.self, forKey: key))
        case "panel.view": .panelView(try container.decode(PanelView.self, forKey: key))
        default: throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Unknown event \(name)")
        }
    }
}

public struct SequencedEvent: Sendable, Equatable {
    public var seq: UInt64
    public var event: Event

    public init(seq: UInt64, event: Event) {
        self.seq = seq
        self.event = event
    }
}

/// One JSON control message on the wire.
public enum Envelope: Sendable, Equatable {
    case request(id: UInt64, Request)
    case response(id: UInt64, Response)
    case event(SequencedEvent)
    /// One event in an agent's conversation stream, sent to connections subscribed to that agent.
    case stream(AgentStreamEvent)
    /// A terminal stream's lifecycle notice (exit, close, overflow, dropped input), sent to subscribed connections.
    case terminalNotice(TerminalNotice)
    /// A session's diff summary, pushed to connections subscribed with `diff.subscribe` whenever its content changes.
    case diff(DiffSummary)
    /// The machine-wide build/test queue, pushed to connections subscribed with `slots.subscribe` whenever it changes. Added in 46 (#192).
    case slots(SlotSnapshot)
    /// New records of a job's timeline, pushed to connections following it with `slots.follow`. Added in 99 (#706).
    case slotTimeline(SlotTimelineDelta)
    /// Folders of a session whose listing may have changed, pushed to connections subscribed with `files.subscribe`.
    /// Added in 48 (#226).
    case filesChanged(FilesChanged)
    /// A followed file changed, pushed to connections that sent `files.watch` for it. Added in 86 (#474).
    case fileChanged(FileChanged)
    /// Ops applied to a buffer, pushed to every connection holding it (`editor.open`). Added in 167 (#1168).
    case editorOps(EditorOps)
    /// A held buffer's editability changed or it ended for this connection. Added in 167 (#1168).
    case editorState(EditorState)
    /// A held buffer's autosave outcome changed (on disk up to a revision, or a write failed). Added in 169 (#1204).
    case editorSaved(EditorSaved)
    /// A session's discovered dev servers, pushed to connections subscribed with `ports.subscribe`. Added in 54 (#257).
    case ports(PortsSnapshot)
    /// A session's simulator devices and attached-device state, pushed to connections subscribed with `simulator.subscribe`;
    /// full replacement. Added in 67 (#290).
    case simulator(SimulatorState)
    /// A browser media stream the daemon ended, pushed to the connection that owns it. Added in 74 (#317).
    case browserMediaEnded(BrowserMediaEnded)
    /// The daemon asks this connection alone to draw a panel picture (ADR 0052); answered with `panel.render.answer`.
    /// Sent only to a Mac app connection at 211 or later. Added in 211 (#1427).
    case panelRender(PanelRender)
    /// A host notification, pushed to connections subscribed with `notifications.subscribe`. Added in 59 (#177).
    case notification(HostNotification)
    /// The local connection's nonce (`ConnectionNonce`), sent first, before hello. Added in 93 (#515, ADR 0007).
    case connectionNonce(ConnectionNonce)
}

extension Envelope: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, id, seq, method, params, ok, result, error, event, payload, agent, terminal, stream
    }

    private enum ResultKeys: String, CodingKey {
        case kind, value
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "req":
            let id = try container.decode(UInt64.self, forKey: .id)
            let method = try container.decode(String.self, forKey: .method)
            self = .request(id: id, try Request.decode(method: method, from: container, key: .params))
        case "res":
            let id = try container.decode(UInt64.self, forKey: .id)
            if try container.decode(Bool.self, forKey: .ok) {
                let result = try container.nestedContainer(keyedBy: ResultKeys.self, forKey: .result)
                let kind = try result.decode(String.self, forKey: .kind)
                self = .response(id: id, try Response.decodeSuccess(kind: kind, from: result, key: .value))
            } else {
                self = .response(id: id, .failure(try container.decode(ProtocolError.self, forKey: .error)))
            }
        case "evt":
            let seq = try container.decode(UInt64.self, forKey: .seq)
            let name = try container.decode(String.self, forKey: .event)
            self = .event(SequencedEvent(seq: seq, event: try Event.decode(name: name, from: container, key: .payload)))
        case "stream":
            self = .stream(AgentStreamEvent(
                agentID: try container.decode(AgentID.self, forKey: .agent),
                seq: try container.decode(UInt64.self, forKey: .seq),
                event: try container.decode(AgentEvent.self, forKey: .payload)
            ))
        case "tnote":
            self = .terminalNotice(TerminalNotice(
                terminalID: try container.decode(TerminalID.self, forKey: .terminal),
                streamID: try container.decode(UInt32.self, forKey: .stream),
                kind: try container.decode(TerminalNoticeKind.self, forKey: .payload)
            ))
        case "diff":
            self = .diff(try container.decode(DiffSummary.self, forKey: .payload))
        case "slots":
            self = .slots(try container.decode(SlotSnapshot.self, forKey: .payload))
        case "slots.timeline":
            self = .slotTimeline(try container.decode(SlotTimelineDelta.self, forKey: .payload))
        case "files":
            self = .filesChanged(try container.decode(FilesChanged.self, forKey: .payload))
        case "file":
            self = .fileChanged(try container.decode(FileChanged.self, forKey: .payload))
        case "editor.ops":
            self = .editorOps(try container.decode(EditorOps.self, forKey: .payload))
        case "editor.state":
            self = .editorState(try container.decode(EditorState.self, forKey: .payload))
        case "editor.saved":
            self = .editorSaved(try container.decode(EditorSaved.self, forKey: .payload))
        case "ports":
            self = .ports(try container.decode(PortsSnapshot.self, forKey: .payload))
        case "simulator":
            self = .simulator(try container.decode(SimulatorState.self, forKey: .payload))
        case "browser.media.ended":
            self = .browserMediaEnded(try container.decode(BrowserMediaEnded.self, forKey: .payload))
        case "panel.render":
            self = .panelRender(try container.decode(PanelRender.self, forKey: .payload))
        case "notification":
            self = .notification(try container.decode(HostNotification.self, forKey: .payload))
        case "nonce":
            self = .connectionNonce(try container.decode(ConnectionNonce.self, forKey: .payload))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown envelope type \(type)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .request(id, request):
            try container.encode("req", forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(request.method, forKey: .method)
            try request.encodeParams(into: &container, key: .params)
        case let .response(id, response):
            try container.encode("res", forKey: .type)
            try container.encode(id, forKey: .id)
            if case let .failure(error) = response {
                try container.encode(false, forKey: .ok)
                try container.encode(error, forKey: .error)
            } else {
                try container.encode(true, forKey: .ok)
                var result = container.nestedContainer(keyedBy: ResultKeys.self, forKey: .result)
                try response.encodeSuccess(into: &result, kindKey: .kind, valueKey: .value)
            }
        case let .event(sequenced):
            try container.encode("evt", forKey: .type)
            try container.encode(sequenced.seq, forKey: .seq)
            try container.encode(sequenced.event.name, forKey: .event)
            try sequenced.event.encodePayload(into: &container, key: .payload)
        case let .stream(streamed):
            try container.encode("stream", forKey: .type)
            try container.encode(streamed.agentID, forKey: .agent)
            try container.encode(streamed.seq, forKey: .seq)
            try container.encode(streamed.event, forKey: .payload)
        case let .terminalNotice(notice):
            try container.encode("tnote", forKey: .type)
            try container.encode(notice.terminalID, forKey: .terminal)
            try container.encode(notice.streamID, forKey: .stream)
            try container.encode(notice.kind, forKey: .payload)
        case let .diff(summary):
            try container.encode("diff", forKey: .type)
            try container.encode(summary, forKey: .payload)
        case let .slots(snapshot):
            try container.encode("slots", forKey: .type)
            try container.encode(snapshot, forKey: .payload)
        case let .slotTimeline(delta):
            try container.encode("slots.timeline", forKey: .type)
            try container.encode(delta, forKey: .payload)
        case let .filesChanged(change):
            try container.encode("files", forKey: .type)
            try container.encode(change, forKey: .payload)
        case let .fileChanged(change):
            try container.encode("file", forKey: .type)
            try container.encode(change, forKey: .payload)
        case let .editorOps(ops):
            try container.encode("editor.ops", forKey: .type)
            try container.encode(ops, forKey: .payload)
        case let .editorState(state):
            try container.encode("editor.state", forKey: .type)
            try container.encode(state, forKey: .payload)
        case let .editorSaved(saved):
            try container.encode("editor.saved", forKey: .type)
            try container.encode(saved, forKey: .payload)
        case let .ports(snapshot):
            try container.encode("ports", forKey: .type)
            try container.encode(snapshot, forKey: .payload)
        case let .simulator(state):
            try container.encode("simulator", forKey: .type)
            try container.encode(state, forKey: .payload)
        case let .browserMediaEnded(ended):
            try container.encode("browser.media.ended", forKey: .type)
            try container.encode(ended, forKey: .payload)
        case let .panelRender(render):
            try container.encode("panel.render", forKey: .type)
            try container.encode(render, forKey: .payload)
        case let .notification(notification):
            try container.encode("notification", forKey: .type)
            try container.encode(notification, forKey: .payload)
        case let .connectionNonce(nonce):
            try container.encode("nonce", forKey: .type)
            try container.encode(nonce, forKey: .payload)
        }
    }
}
