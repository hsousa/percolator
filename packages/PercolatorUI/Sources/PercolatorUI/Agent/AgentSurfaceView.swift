import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The agent tab: transcript above, composer below. Owns nothing: the caller hands it the shared `AgentSession` and the
/// daemon's `AgentActivity` for the agent (from `DaemonStore`), which decides whether a turn is running.
public struct AgentSurfaceView: View {
    let session: AgentSession
    let activity: AgentActivity
    let wantsFocus: Bool
    /// Whether this surface is the window's focused tab (the host's remembered focus); a pending request's bare-key
    /// shortcuts bind only then. Hosts without tabs leave it true.
    let hasSurfaceFocus: Bool
    let onFocusGained: (() -> Void)?
    let draft: String
    let onDraftChange: (String) -> Void
    let limitAccountName: String?
    let limitAutoResumes: Bool
    let accountChoices: [AccountPickerEntry]
    let onSwitchAccount: ((AccountID?) -> Void)?
    let onOpenURL: (URL) -> Void
    let onOpenTasks: ((String?) -> Void)?
    let statusBar: StatusBarModel.Input?
    let slot: (@MainActor () -> [SlotStatus])?
    let context: (@MainActor () -> ContextUsage?)?
    let onPick: ((AgentSettings) async -> Void)?
    /// A refused pick the toolbar shows itself (#1077, iOS); nil: none, or the host shows it.
    let pickRefusal: PickRefusal?
    let onClear: (() async throws -> Void)?
    let sessionHooks: SessionSlashHooks
    let projectCommands: [String]?
    let hostCommands: [String]
    let providerID: String
    let commandDetails: [String: SlashCommandDetail]
    let commandUsage: [String: SlashCommandUse]
    let onSlashCommandUsed: ((String) -> Void)?
    let startError: String?
    let onSent: () -> Void
    let provider: ProviderInfo?
    let linkPreviewer: LinkPreviewer?
    /// Transcript file links, inline images and the picture viewer (#477); nil: links pass through, images show captions.
    let files: TranscriptFiles?
    let onFork: (@MainActor @Sendable (MessageTarget) -> Void)?
    let attachments: ComposerAttachmentsInput?
    let providerBlock: ProviderBlock?
    let onNewSessionInstead: ((String) -> Void)?
    let onArchiveInstead: (() -> Void)?
    let providerRecovery: ProviderRecovery
    /// This session's pending spawn plan (#1069) and the answer path; nil `onAnswerSpawn` (a host without one) shows none.
    let spawnApprovals: [PendingSpawnPlan]
    let onAnswerSpawn: (@MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void)?
    /// The session's work in the merge queue (#1592): its line above the composer, and its first approval as a card.
    let mergeQueue: AgentMergeQueue
    /// The projects the session's agents ask for (#1732), as cards.
    let projectRequests: AgentProjectRequests
    /// A remote host's name for its cards.
    let hostName: String?
    /// Fixes a refused model (#814, `ModelProblemFix`): the host applies the write to the layer it came from and surfaces a
    /// refusal itself. Nil hides the banner.
    let onFixModel: ((ModelProblemFix.Action) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The composer's field is first responder (both ways; a plain Bool: `ComposerTextView.focus`).
    @State private var composerFocused = false
    #if os(macOS)
    /// The transcript's view for the composer's type-ahead (#600): text there redirects to this composer only.
    @State private var typeAheadLink = ComposerTypeAheadLink()
    #endif
    /// The host's per-agent state for this agent (ADR 0016); nil: `ownState`.
    let state: AgentSurfaceState?
    /// Stands in for a host that owns none (iOS until #796, package tests): lives and dies with this view.
    @State private var ownState = AgentSurfaceState()
    /// Per-agent view state (follow and jump requests, the composer's model): never `@State` here.
    private var surface: AgentSurfaceState { state ?? ownState }
    /// The agent shown now, for work that finishes after a switch (it focuses only its own agent's composer).
    @State private var shown = AgentSurfaceShown()
    /// The transcript's attachment thumbnails and Quick Look for this agent (one per surface: the table compares identity).
    @State private var transcriptAttachmentsHolder = TranscriptAttachmentsHolder()
    /// Marks `surface.body` of the session switch this surface was built for (#743).
    @State private var switchMarker = SessionSwitchMarker()
    /// The viewer's zoom (iOS, #479): `ImageViewerZoomAnchor` is its source.
    @Namespace private var viewerZoom
    @Environment(\.sessionSwitchProbe) private var switchProbe

    /// The usage limit banner: `limitAccountName` names the limited account when it isn't Default (see
    /// `LimitBannerModel.accountName`), `limitAutoResumes` says it continues after the reset, `accountChoices` are the accounts the session can switch to
    /// (`LimitBannerModel.switchChoices`; a started session's switch asks first in the host; empty hides Switch account, as does a nil `onSwitchAccount`), and
    /// `onOpenURL` opens Get more usage's page (the app decides whether it really opens). `onOpenTasks` opens the Tasks
    /// tab, with a task selected when given a key (nil hides the tasks badge and "Open in Tasks").
    /// The composer's toolbar row (#1071) shows `statusBar` (nil hides its settings and gauge) and sends its picks to
    /// `onPick`, which surfaces a refusal itself (the Mac app puts it in the window's alert).
    /// `slot` (the session's place in the build/test queue, read by the transcript only, so a queue push re-runs just it)
    /// shows on the activity line while a tool runs (#1073);
    /// `context` (#630, read by the toolbar itself: an `agent.context` tick re-runs only it) replaces
    /// `statusBar.agent.context`.
    /// `onClear` runs `/clear` (a throw is shown
    /// inline in the composer); `sessionHooks` run `/archive`, `/rename`, `/diff` and `/fork` (`fork` is dropped where Fork isn't
    /// offered: `AgentSurfaceRules.offersFork`); nil hides/sends those commands as prompts. `projectCommands` (the project's last known slash
    /// commands, united with the agent's own) and `hostCommands` (used while both are empty) feed the composer's known
    /// list (`SlashCommandSource.known`, #197). `commandDetails` (the provider's descriptions and argument hints by name)
    /// fill the slash popover's footer and decide whether a pick runs or only completes. `commandUsage` (the host's run
    /// counts, #824) ranks the popover; `onSlashCommandUsed` reports a run (nil: none counted).
    /// `startError` (why the session's first prompt couldn't start) shows above the composer; `onSent` runs on every
    /// prompt sent from the composer without a draft (the host clears the error then); a draft's sends run the host's
    /// `ComposerDraft.Hooks.didSend` instead, shown or not (#800). `provider` is what gates the tasks chip, the turn
    /// cost and the usage link (`ProviderInfo.effective`: nil is Claude's capabilities). `linkPreviewer` gives transcript links
    /// a preview card on click (nil: links only open). `onFork` opens the fork sheet for a reply; nil hides Fork (the
    /// provider can't fork). `attachments` gives the composer its + menu, paste, drop and strip and the transcript its
    /// thumbnails (`\.attachmentPreviews`); nil: none (#130).
    /// `providerBlock` (#235: the agent's provider can't run on the host, `ProviderAvailability.composerBlock`) shows
    /// its notice above the composer and disables send, slash commands, Retry, Fork and queue edits; Interrupt stays.
    /// `onNewSessionInstead` gets the last prompt (`""` when none); `onArchiveInstead` nil hides Archive (the home).
    /// `providerRecovery` (#457): the banner's Check Again, Open Settings and Switch.
    /// `state` (ADR 0016): the host's per-agent state object for this agent; nil keeps one with the view.
    public init(
        session: AgentSession, activity: AgentActivity,
        wantsFocus: Bool = false, hasSurfaceFocus: Bool = true, onFocusGained: (() -> Void)? = nil,
        draft: String = "", onDraftChange: @escaping (String) -> Void = { _ in },
        limitAccountName: String? = nil, limitAutoResumes: Bool = false, accountChoices: [AccountPickerEntry] = [],
        onSwitchAccount: ((AccountID?) -> Void)? = nil, onOpenURL: @escaping (URL) -> Void = { _ in },
        onOpenTasks: ((String?) -> Void)? = nil,
        statusBar: StatusBarModel.Input? = nil, slot: (@MainActor () -> [SlotStatus])? = nil,
        context: (@MainActor () -> ContextUsage?)? = nil,
        onPick: ((AgentSettings) async -> Void)? = nil,
        pickRefusal: PickRefusal? = nil,
        onClear: (() async throws -> Void)? = nil,
        sessionHooks: SessionSlashHooks = SessionSlashHooks(),
        projectCommands: [String]? = nil, hostCommands: [String] = [], providerID: String = "claude",
        commandDetails: [String: SlashCommandDetail] = [:],
        commandUsage: [String: SlashCommandUse] = [:], onSlashCommandUsed: ((String) -> Void)? = nil,
        startError: String? = nil, onSent: @escaping () -> Void = {}, provider: ProviderInfo? = nil,
        linkPreviewer: LinkPreviewer? = nil, files: TranscriptFiles? = nil,
        onFork: (@MainActor @Sendable (MessageTarget) -> Void)? = nil,
        attachments: ComposerAttachmentsInput? = nil, providerBlock: ProviderBlock? = nil,
        onNewSessionInstead: ((String) -> Void)? = nil, onArchiveInstead: (() -> Void)? = nil,
        providerRecovery: ProviderRecovery = ProviderRecovery(), state: AgentSurfaceState? = nil,
        spawnApprovals: [PendingSpawnPlan] = [],
        onAnswerSpawn: (@MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void)? = nil,
        mergeQueue: AgentMergeQueue = AgentMergeQueue(), projectRequests: AgentProjectRequests = AgentProjectRequests(), hostName: String? = nil,
        onFixModel: ((ModelProblemFix.Action) -> Void)? = nil
    ) {
        self.onFixModel = onFixModel
        self.hostName = hostName
        self.mergeQueue = mergeQueue
        self.projectRequests = projectRequests
        self.spawnApprovals = spawnApprovals
        self.onAnswerSpawn = onAnswerSpawn
        self.state = state
        self.providerRecovery = providerRecovery
        self.providerBlock = providerBlock
        self.onNewSessionInstead = onNewSessionInstead
        self.onArchiveInstead = onArchiveInstead
        self.onFork = onFork
        self.attachments = attachments
        self.provider = provider
        self.linkPreviewer = linkPreviewer
        self.files = files
        self.projectCommands = projectCommands
        self.hostCommands = hostCommands
        self.providerID = providerID
        self.commandDetails = commandDetails
        self.commandUsage = commandUsage
        self.onSlashCommandUsed = onSlashCommandUsed
        self.startError = startError
        self.onSent = onSent
        self.onOpenTasks = onOpenTasks
        self.statusBar = statusBar
        self.slot = slot
        self.context = context
        self.onPick = onPick
        self.pickRefusal = pickRefusal
        self.onClear = onClear
        self.sessionHooks = sessionHooks
        self.limitAccountName = limitAccountName
        self.limitAutoResumes = limitAutoResumes
        self.accountChoices = accountChoices
        self.onSwitchAccount = onSwitchAccount
        self.onOpenURL = onOpenURL
        self.draft = draft
        self.onDraftChange = onDraftChange
        self.session = session
        self.wantsFocus = wantsFocus
        self.hasSurfaceFocus = hasSurfaceFocus
        self.onFocusGained = onFocusGained
        self.activity = activity
    }

    /// The composer's toolbar row (#1071), kept across agents (its menus are AppKit pop-ups): per-agent state in
    /// `surface.statusBar` (#794). Nil without a status input or `onPick`.
    private var toolbar: ComposerToolbar? {
        guard let statusBar, let onPick else { return nil }
        let open = TasksGating.gated(onOpenTasks, provider: provider)
        var toolbar = ComposerToolbar(
            input: statusBar, context: context, onPick: onPick, state: surface.statusBar,
            runningTasks: { [session] in session.tasks.filter(\.isRunning).count },
            onOpenTasks: open.map { open in { open(nil) } }, contextActions: contextActions)
        toolbar.refusal = pickRefusal
        return toolbar
    }

    /// The commands the agent takes, as the composer lists them.
    private var knownCommands: [String] {
        SlashCommandSource.known(
            live: ComposerState.liveCommands(session.slashCommands, providerSlashCommands: ProviderInfo.effective(provider).slashCommands),
            project: projectCommands, host: hostCommands)
    }

    /// The usage popover's context commands and their facts (#935). Failures go to the toast: a command sent from here is not the composer's.
    private var contextActions: ContextActions {
        let info = ProviderInfo.effective(provider)
        let toast = surface.toast
        let session = session
        let onClear = onClear
        return ContextActions(
            providerListsCommands: info.slashCommands,
            known: knownCommands,
            canClear: onClear != nil,
            disabled: AgentSurfaceRules.composerDisabled(block: providerBlock),
            isTurnActive: activity.isTurnActive,
            compact: {
                Task { await toast.runSend({ await session.send(ContextMenuModel.compactPrompt) }, failure: { session.failure }) }
            },
            clear: { Task { await toast.run { try await onClear?() } } })
    }

    /// Reads no `session.conversation` (#638): a streamed publish re-runs only `AgentTranscriptSection` and
    /// its task card (#363), never this body, so the composer and status bar stay put.
    public var body: some View {
        let facts = bodyFacts()
        let showsEmptyState = AgentSurfaceRules.showsEmptyState(
            phase: facts.phase, hasItems: facts.hasItems, isTurnActive: activity.isTurnActive, hasAsk: hasAsk
        )
        VStack(spacing: 0) {
            Group {
                if showsEmptyState {
                    AgentEmptyState()
                } else {
                    transcript(facts)
                }
            }
            // The composer and the notices stacked with it float over the transcript's bottom (#1105): the transcript
            // scrolls behind the glass bubble, reading this inset as its bottom spacer.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomStack(facts) }
        }
        // Another agent shown in this surface (ADR 0016): its banners show at once (the inner transaction wins).
        .transaction(value: session.agentID) { $0.animation = nil }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: startError)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: activity.modelProblem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: LimitBannerModel.bannerLimit(for: activity) != nil)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: providerBlock != nil)
        .overlay(alignment: .bottom) { ActionToast(model: surface.toast).padding(.bottom, Spacing.xl) }
        // The height the surface is offered, not what its children add up to: measuring an overflowing stack would raise
        // the cap that made it overflow.
        .frame(minHeight: 0, maxHeight: .infinity)
        // The composer's slash popover floats over everything above the composer, from a layer the size of the surface.
        .overlayPreferenceValue(SlashPopoverRequestKey.self) { request in
            SlashPopoverLayer(request: request)
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: request?.isDrawn == true)
        }
        .onChange(of: composerFocused) { _, focused in
            if focused { onFocusGained?() }
        }
        .task(id: session.agentID) {
            // Per agent shown (ADR 0016): the focus the person had in this agent when they left it.
            let switched = shown.restoring(session.agentID)
            guard wantsFocus else {
                // A kept field switched to an agent whose focus was elsewhere lets it go.
                if switched { composerFocused = false }
                return
            }
            // One turn later when the view (re)appears: set while it is being attached, the text field isn't in the
            // window yet. A kept field switched to another agent is.
            if !switched {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            composerFocused = true
        }
        .onChange(of: InsertionChange(agent: session.agentID, request: surface.insertionRequest), initial: true) {
            // A panel's composer.insert (#1425), held until this agent shows: into its draft, then the field focused.
            let insertions = surface.takeInsertions()
            guard !insertions.isEmpty else { return }
            for insertion in insertions { surface.composer.restore(insertion, in: composerTarget) }
            composerFocused = true
        }
        .onChange(of: EmptyStateChange(agent: session.agentID, shows: showsEmptyState)) { old, new in
            // A fresh agent invites its first prompt: put the cursor where it is typed. Not an agent switch of a kept
            // surface to one already empty (that would take the window's focus).
            if new.shows, old.agent == new.agent { composerFocused = true }
        }
        .onChange(of: facts.pendingRequests.first?.id) { old, new in
            // The composer usually keeps focus after sending, which would leave ⏎ / ⌘⌫ unreachable.
            let sending = attachments?.draft.sendingText ?? surface.composer.sendingText
            let text = surface.composer.text(in: composerTarget)
            if PendingShortcuts.shouldResignComposerFocus(
                previousFirst: old, currentFirst: new, text: text, sending: sending, typedRecently: surface.composer.typedRecently) {
                composerFocused = false
            }
        }
        .overlay {
            if facts.phase == .loading && !facts.hasItems { DelayedProgressView() }
        }
        .environment(\.providerInfo, provider)
        .environment(\.knownCommands, KnownCommands(names: Set(knownCommands)))
        .transcriptStyleEnvironment()
        #if os(macOS)
        .environment(\.composerTypeAheadLink, typeAheadLink)
        #endif
        .environment(\.linkPreviewer, linkPreviewer)
        .environment(\.transcriptFiles, files)
        #if os(iOS)
        // The viewer zooms out of the tapped picture and back into it (#479): the transcript is drawn by UIKit cells, so
        // a clear stand-in sits where the picture was (`TranscriptFiles.zoomSource`, window coordinates).
        .background { ImageViewerZoomAnchor(source: files?.zoomSource, namespace: viewerZoom) }
        // Full screen at every width (an iPad sheet is a form-sized card).
        .fullScreenCover(item: viewing) { item in
            if let files {
                ImageViewerSheet(item: item, files: files)
                    .navigationTransition(.zoom(sourceID: item.id, in: viewerZoom))
            }
        }
        #else
        .sheet(item: viewing) { item in
            if let files { ImageViewerSheet(item: item, files: files) }
        }
        #endif
        // Over the chat, back to the card (#1732). Another agent's stays with it.
        .sheet(item: Binding(get: { surface.locationPicker }, set: { surface.locationPicker = $0 })) { picker in
            LocationPickerSheet(model: picker, openPrivacySettings: projectRequests.openPrivacySettings)
        }
        .environment(\.attachmentPreviews, attachments?.previews)
        .environment(\.transcriptAttachments, transcriptAttachmentsHolder.resolve(agent: session.agentID, input: attachments))
        .environment(\.openTask, TasksGating.gated(onOpenTasks.map { open in { key in open(key) } }, provider: provider))
        .environment(\.openLanding, mergeQueue.onLanding.map { open in { landing in open(landing) } })
        .environment(\.archiveLanded, mergeQueue.archiveLanded)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-surface")
    }

    /// Something of the session's asks the person in the transcript's last rows, with or without a conversation above it.
    private var hasAsk: Bool {
        mergeQueue.shownConsent != nil || !projectRequests.pending.isEmpty || (onAnswerSpawn != nil && !spawnApprovals.isEmpty)
    }

    private func transcript(_ facts: AgentSurfaceFacts) -> some View {
        AgentTranscriptSection(
            session: session, activity: activity, providerBlock: providerBlock, state: surface,
            queue: queueActions, fork: forkAction, linkPreviewer: linkPreviewer,
            pendingQuestionHost: PendingQuestionHost(
                session: session, composerFocused: composerFocused, surfaceHasFocus: hasSurfaceFocus,
                onFocusGained: onFocusGained, spawnAnswer: onAnswerSpawn,
                mergeAnswer: mergeQueue.onAnswer, mergeDrafts: mergeQueue.drafts,
                projectModel: { [surface, projectRequests] in surface.projectRequest($0, in: projectRequests) },
                chooseLocation: { [surface] in surface.locationPicker = $0 },
                hostName: hostName,
                shortcutOwner: PendingQuestionInsertion.shortcutOwner(
                    requests: facts.pendingRequests, spawns: spawnApprovals, projects: projectRequests.pending, merge: mergeQueue.shownConsent)
            ),
            spawnApprovals: onAnswerSpawn == nil ? [] : spawnApprovals,
            projectRequests: projectRequests.pending,
            mergeConsent: mergeQueue.shownConsent,
            slot: slot
        )
    }

    /// What floats over the transcript's bottom (#1105): the agent's notices (opaque under the card's own shape only,
    /// #1397) above the glass composer.
    private func bottomStack(_ facts: AgentSurfaceFacts) -> some View {
        let limit = LimitBannerModel.bannerLimit(for: activity)
        let problem = onFixModel == nil ? nil : ModelProblemBannerModel.bannerProblem(for: activity)
        let meetsTranscript = AgentSurfaceRules.composerMeetsTranscript(
            hasLimit: limit != nil, hasModelProblem: problem != nil, hasStartError: startError != nil, hasProviderBlock: providerBlock != nil,
            hasLanding: mergeQueue.landing != nil
        )
        return VStack(spacing: 0) {
            AgentNotices(
                agent: session.agentID, provider: provider, block: providerBlock, recovery: providerRecovery,
                onNewSession: onNewSessionInstead.map { open in
                    { [session] in open(AgentSurfaceRules.newSessionPrompt(in: session.conversation)) }
                },
                onArchive: onArchiveInstead, startError: startError, modelProblem: problem,
                models: problem == nil ? [] : ProviderChoices(provider: provider).models(catalog: statusBar?.catalog ?? []),
                onFixModel: onFixModel, limit: limit, limitAccountName: limitAccountName, limitAutoResumes: limitAutoResumes,
                accountChoices: accountChoices, onSwitchAccount: onSwitchAccount, onOpenURL: onOpenURL,
                mergeQueue: mergeQueue
            )
            .contentColumn()
            Composer(
                session: session, isTurnActive: activity.isTurnActive, focus: shown.focus($composerFocused, for: session.agentID),
                disabled: AgentSurfaceRules.composerDisabled(block: providerBlock),
                initialText: draft, onSend: { [surface] in surface.follow(); onSent() }, onDraftChange: onDraftChange,
                toolbar: toolbar, onClear: onClear,
                sessionHooks: composerSessionHooks, model: surface.composer,
                projectCommands: projectCommands, hostCommands: hostCommands, providerID: providerID,
                providerSlashCommands: ProviderInfo.effective(provider).slashCommands, attachments: attachments,
                commandDetails: commandDetails,
                typeAhead: true,
                typeAheadKeptDigits: PendingShortcuts.keptDigits(pending: facts.pendingRequests, surfaceHasFocus: hasSurfaceFocus),
                typeAheadClaimsClicks: PendingShortcuts.claimsClicks(pendingRequests: facts.pendingRequests.count, surfaceHasFocus: hasSurfaceFocus),
                surfaceHasFocus: hasSurfaceFocus, commandUsage: commandUsage, onSlashCommandUsed: onSlashCommandUsed,
                meetsTranscript: meetsTranscript, history: composerHistory,
                choosesDelivery: AgentSurfaceRules.deliversNow(activity, pendingRequests: facts.pendingRequests.count)
            )
            // A click in the composer chooses it even when `composerFocused` doesn't change (the field already first
            // responder while this surface wasn't the chosen one).
            .simultaneousGesture(TapGesture().onEnded { onFocusGained?() })
            .contentColumn()
        }
    }

    /// The body's session reads, counted as one `view.body` run (#638).
    private func bodyFacts() -> AgentSurfaceFacts {
        Perf.client.emitEvent(Perf.Name.viewBody, "agent.surface")
        shown.show(session.agentID)
        switchMarker.mark(.surfaceBody, on: switchProbe ?? .shared, shown: session.agentID)
        return AgentSurfaceFacts(session: session)
    }

    /// The picture viewer sheet's item (`TranscriptFiles.viewing`, set by a click in a transcript cell).
    private var viewing: Binding<ImageViewerItem?> {
        Binding(get: { files?.viewing }, set: { files?.viewing = $0 })
    }

    /// Fork from Here on this surface's agent; none while the provider can't
    /// fork, or the host offers none. The revision follows the running turn, so cells refresh when a turn starts or ends.
    private var forkAction: ForkAction? {
        guard let onFork, AgentSurfaceRules.offersFork(provider: provider, block: providerBlock) else { return nil }
        return ForkAction(perform: onFork, revision: AgentSurfaceRules.forkRevision(isTurnActive: activity.isTurnActive))
    }

    /// The session commands the composer runs: `/fork` only where Fork from Here is offered.
    private var composerSessionHooks: SessionSlashHooks {
        sessionHooks.offering(fork: AgentSurfaceRules.offersFork(provider: provider, block: providerBlock))
    }

    /// Where this agent's composer text lives and is written (`ComposerModel.Target`).
    private var composerTarget: ComposerModel.Target {
        ComposerModel.Target(draft: attachments?.draft, initialText: draft, write: onDraftChange)
    }

    /// ↑/↓ in the composer (#613): the agent's sent prompts (older pages loaded on demand) and its newest queued prompt,
    /// taken through the queue row's Edit. Read at the key press, never in this body.
    private var composerHistory: ComposerHistorySource {
        let surface = self.surface
        let edit = queueActions.edit
        return ComposerHistorySource(
            prompts: { [session] in session.conversation.promptHistory },
            // A page already loading (the transcript scrolled up): ↑ stays put until it lands.
            hasOlder: { [session] in session.hasMore && !session.isLoadingOlder },
            loadOlder: { [session] in await session.loadOlder() },
            newestQueued: { [session, providerBlock] in
                AgentSurfaceRules.queuedForHistory(
                    session.conversation.queue, composerEmpty: surface.composer.isEmpty,
                    locked: AgentSurfaceRules.composerDisabled(block: providerBlock))
            },
            takeQueued: { edit($0) })
    }

    /// A queued message's Edit, Cancel and Send now, on this surface's agent. Edit puts the taken text in the composer
    /// (after anything typed while it was answered) and focuses it; a message already dispatched is taken as nil and
    /// changes nothing.
    private var queueActions: QueueActions {
        // Locked = nothing can be sent: an unavailable provider (#235); the actions say why.
        let locked = AgentSurfaceRules.composerDisabled(block: providerBlock)
        let surface = self.surface
        let deliversNow = AgentSurfaceRules.deliversNow(activity, pendingRequests: session.pendingRequests.count)
        let edit = AgentSurfaceRules.queueEditState(composerEmpty: surface.composer.isEmpty, locked: locked, deliversNow: deliversNow)
        let target = composerTarget
        // Focuses the composer only while it still shows this agent when the take is answered (#794).
        let focus = shown.focus($composerFocused, for: session.agentID)
        var actions = QueueActions(
            sendNow: { [session] id in
                surface.follow()
                Task { await session.sendNow(id) }
            },
            cancel: { [session] id in Task { await session.cancelQueued(id) } },
            edit: { [session] id in
                // Re-checked when clicked: a cell may still show an Edit enabled a frame before the composer had text.
                let locked = AgentSurfaceRules.composerDisabled(block: providerBlock)
                guard AgentSurfaceRules.queueEditState(composerEmpty: surface.composer.isEmpty, locked: locked).canEdit else { return }
                Task {
                    guard surface.insert(taking: await session.takeQueued(id), in: target) else { return }
                    focus.wrappedValue = true
                }
            },
            canEdit: edit.canEdit, locked: locked, revision: edit.revision
        )
        actions.offersEdit = Composer.hasField
        actions.deliversNow = deliversNow
        actions.deliver = { [session] id in
            surface.follow()
            Task { await session.sendNow(id, deliver: true) }
        }
        return actions
    }
}

/// Whether the shown agent's empty state shows, with the agent (a kept surface's switch is no change of it).
struct EmptyStateChange: Equatable {
    let agent: AgentID
    let shows: Bool
}

/// The agent shown and its held panel inserts' count (`AgentSurfaceState.insertionRequest`, #1425).
struct InsertionChange: Equatable {
    let agent: AgentID
    let request: Int
}

extension View {
    /// The side inset of the agent surface's content (`AgentSurfaceRules.blockInset`) at the view's size class.
    func agentBlockInset() -> some View { modifier(AgentBlockInset()) }
}

private struct AgentBlockInset: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content.padding(.horizontal, AgentSurfaceRules.blockInset(sizeClass))
    }
}

enum AgentSurfaceRules {
    /// The horizontal inset of the blocks between the transcript and the composer (todo strip, pending requests, limit
    /// banner), so their content lines up.
    static func blockInset(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat { sizeClass == .compact ? Spacing.xl : Spacing.xxl }

    /// A live agent that has never said or been told anything: invite the first prompt instead of a blank transcript.
    /// Never over a question to the person (`hasAsk`), which is a row of the transcript.
    static func showsEmptyState(phase: AgentSession.Phase, hasItems: Bool, isTurnActive: Bool, hasAsk: Bool = false) -> Bool {
        phase == .live && !hasItems && !isTurnActive && !hasAsk
    }

    /// What Retry sends: the last top-level prompt's text with its attachments (number and id; the daemon fills `info`).
    static func retryPrompt(in conversation: Conversation) -> (text: String, attachments: [PromptAttachment])? {
        guard let message = conversation.lastPromptMessage else { return nil }
        return (message.text, (message.attachments ?? []).map { PromptAttachment(number: $0.number, id: $0.id) })
    }

    /// Nothing is stacked between the transcript and the composer (#1105): the bubble takes no top padding.
    static func composerMeetsTranscript(hasLimit: Bool, hasModelProblem: Bool, hasStartError: Bool, hasProviderBlock: Bool, hasLanding: Bool = false) -> Bool {
        !hasLimit && !hasModelProblem && !hasStartError && !hasProviderBlock && !hasLanding
    }

    /// Why the composer can't send (#235): an unavailable provider.
    static func composerDisabled(block: ProviderBlock?) -> ComposerDisabledReason? {
        block == nil ? nil : .providerUnavailable
    }

    /// Fork runs the provider's binary: none while it can't run (#235), nor when it can't fork (`effective` capability).
    static func offersFork(provider: ProviderInfo?, block: ProviderBlock? = nil) -> Bool {
        block == nil && ProviderInfo.effective(provider).fork
    }

    /// New Session…'s opening prompt: the conversation's last top-level prompt (loaded items only), else empty.
    static func newSessionPrompt(in conversation: Conversation) -> String { conversation.lastPrompt ?? "" }

    /// What Fork's revision follows: whether a turn is running (the last reply only becomes a fork point when it ends).
    static func forkRevision(isTurnActive: Bool) -> Int { isTurnActive ? 1 : 0 }

    /// Whether a message sent now goes into the running turn (#1512), so the person can choose to send it after instead: not
    /// while a request waits (typing declines it and starts a turn, #930).
    static func deliversNow(_ activity: AgentActivity, pendingRequests: Int) -> Bool {
        activity.isTurnActive && activity.deliversMidTurn && !activity.isWaiting && pendingRequests == 0
    }

    /// A queued message's Edit is offered only on an empty composer (it would overwrite a draft otherwise) and never while
    /// sending is locked (unavailable provider; nor is Send now). The revision follows both inputs
    /// (each lock reason its own bit), so the transcript refreshes its cells exactly when Edit or Send now (or the reason
    /// they show) changes.
    static func queueEditState(
        composerEmpty: Bool, locked: ComposerDisabledReason?, deliversNow: Bool = false
    ) -> (canEdit: Bool, revision: Int) {
        let lockBits = switch locked {
        case .providerUnavailable: 4
        case nil: 0
        }
        return (composerEmpty && locked == nil, (composerEmpty ? 1 : 0) | (deliversNow ? 2 : 0) | lockBits)
    }

    /// The queued prompt ↑ on an empty composer takes first (#613): the newest, through the queue row's Edit and its gates
    /// (`queueEditState`); nil when there is none or Edit isn't offered (one made from page notes has none, #1644).
    static func queuedForHistory(_ queue: PromptQueue?, composerEmpty: Bool, locked: ComposerDisabledReason?) -> String? {
        guard queueEditState(composerEmpty: composerEmpty, locked: locked).canEdit else { return nil }
        return queue?.items.last { $0.notes == nil }?.id
    }

    /// What a queued message's Edit hands the composer once the daemon answers the take: nil (nothing changes, no focus)
    /// when the message was already dispatched or gone; otherwise the taken text and attachments (the composer model puts
    /// them after anything typed meanwhile, `ComposerState.text(afterTaking:)`, `ComposerAttachmentFlow.restore`).
    static func insertion(taking taken: QueueTaken?) -> ComposerInsertion? {
        guard let taken else { return nil }
        return ComposerInsertion(text: taken.text, attachments: taken.attachments ?? [])
    }
}

enum PendingShortcuts {
    /// Only the oldest request, not while the person types in the composer, and only on the window's focused surface
    /// (bare keys are window shortcuts: a terminal or another agent in the same window must keep them).
    static func binds(index: Int, composerFocused: Bool, surfaceHasFocus: Bool) -> Bool {
        index == 0 && !composerFocused && surfaceHasFocus
    }

    /// A request's card by id: only while it is still the oldest pending one (a card whose request was just answered,
    /// its row about to go, never binds).
    static func binds(requestID: String, pending: [PermissionRequest], composerFocused: Bool, surfaceHasFocus: Bool) -> Bool {
        binds(requestIDs: [requestID], pending: pending, composerFocused: composerFocused, surfaceHasFocus: surfaceHasFocus)
    }

    /// The question card (#1703), which holds several requests: while the oldest pending one is among them.
    static func binds(requestIDs: [String], pending: [PermissionRequest], composerFocused: Bool, surfaceHasFocus: Bool) -> Bool {
        pending.first.map { requestIDs.contains($0.id) } ?? false && binds(index: 0, composerFocused: composerFocused, surfaceHasFocus: surfaceHasFocus)
    }

    /// The bare digits type-ahead (#600) leaves to the oldest request's card: 1 to this, while a question's card binds
    /// them (the focused surface): its options and Other, of the card's longest question (the shown one is its state).
    /// Every other key types, and sending declines the card (#930).
    static func keptDigits(pending: [PermissionRequest], surfaceHasFocus: Bool) -> Int {
        guard surfaceHasFocus, pending.first?.asksQuestions == true,
              let most = pending.flatMap({ $0.questions ?? [] }).map(\.options.count).max() else { return 0 }
        return min(most + 1, 9)
    }

    /// A transcript click moves the keys to the field (#889) unless a pending card, itself in the transcript, binds them.
    static func claimsClicks(pendingRequests: Int, surfaceHasFocus: Bool) -> Bool {
        pendingRequests == 0 || !surfaceHasFocus
    }

    /// A request became the oldest pending one (first appearance or a new first id): free the shortcuts, unless the
    /// person is mid-message (#930: the next digit would answer the card) or typed in the field within the last second
    /// (#848: a field just emptied is still being typed in). `sending`: the text of a send in flight, which stays in the
    /// field until the daemon answers.
    static func shouldResignComposerFocus<ID: Equatable>(
        previousFirst: ID?, currentFirst: ID?, text: String, sending: String?, typedRecently: Bool = false
    ) -> Bool {
        currentFirst != nil && currentFirst != previousFirst && !typedRecently && (ComposerState.isEmpty(text) || text == sending)
    }
}
