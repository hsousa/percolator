import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The agent tab: transcript above, composer below. Owns nothing: the caller hands it the shared `AgentSession` and the
/// daemon's `AgentActivity` for the agent (from `DaemonStore`), which decides whether a turn is running.
public struct AgentSurfaceView: View {
    let session: AgentSession
    let activity: AgentActivity
    let onReturn: (() -> Void)?
    let wantsFocus: Bool
    /// Whether this surface is the window's focused tab (the host's remembered focus); a pending request's bare-key
    /// shortcuts bind only then. Hosts without tabs leave it true.
    let hasSurfaceFocus: Bool
    let onFocusGained: (() -> Void)?
    let draft: String
    let onDraftChange: (String) -> Void
    let limitAccountName: String?
    let accountChoices: [AccountPickerEntry]
    let onSwitchAccount: ((AccountID?) -> Void)?
    let onOpenURL: (URL) -> Void
    let onOpenTasks: ((String?) -> Void)?
    let statusBar: StatusBarModel.Input?
    let slot: (@MainActor () -> SlotStatus?)?
    let context: (@MainActor () -> ContextUsage?)?
    let onPick: ((AgentSettings) async -> Void)?
    let onOpenTerminal: (() -> Void)?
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
    /// Open spawn requests of this session's agents (#699) and the answer path; nil `onAnswerSpawn` (a host without one) shows none.
    let spawnApprovals: [SpawnApprovalRequest]
    let onAnswerSpawn: (@MainActor (String, SpawnApprovalAnswer) async throws -> Void)?
    /// Messages between sessions held for the person (#701) that this session sent, and the answer path (release or drop).
    let heldMessages: [HeldSessionMessage]
    let onAnswerHeld: (@MainActor (String, Bool) async throws -> Void)?
    /// The host's spawn budget total (ADR 0023), named on a spawn card (#941), and a remote host's name for its cards.
    let spawnBudget: Int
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
    /// The surface's height: a pending request's body scrolls past a share of it (#583).
    @State private var surfaceHeight = 0.0
    /// The transcript's attachment thumbnails and Quick Look for this agent (one per surface: the table compares identity).
    @State private var transcriptAttachmentsHolder = TranscriptAttachmentsHolder()
    /// Marks `surface.body` of the session switch this surface was built for (#743).
    @State private var switchMarker = SessionSwitchMarker()
    @Environment(\.sessionSwitchProbe) private var switchProbe

    /// The usage limit banner: `limitAccountName` names the limited account when it isn't Default (see
    /// `LimitBannerModel.accountName`), `accountChoices` are the accounts the session can switch to
    /// (`LimitBannerModel.switchChoices`; a started session's switch asks first in the host; empty hides Switch account, as does a nil `onSwitchAccount`), and
    /// `onOpenURL` opens Get more usage's page (the app decides whether it really opens). `onOpenTasks` opens the Tasks
    /// tab, with a task selected when given a key (nil hides the tasks chip and "Open in Tasks").
    /// The status bar under the composer shows `statusBar` (nil hides it, as does terminal mode) and sends its picks to
    /// `onPick`, which surfaces a refusal itself (the Mac app puts it in the window's alert).
    /// `slot` (read by the status bar itself, so a queue push re-runs only it) replaces `statusBar.slot` when given;
    /// `context` (#630, read the same way: an `agent.context` tick re-runs only the bar) replaces `statusBar.agent.context`.
    /// `onOpenTerminal` runs `/terminal` and the unknown-command notice's action; `onClear` runs `/clear` (a throw is shown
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
    /// `ProviderUnavailableBanner` and disables send, slash commands, Retry, Fork and queue edits; Interrupt stays.
    /// `onNewSessionInstead` gets the last prompt (`""` when none); `onArchiveInstead` nil hides Archive (the home).
    /// `providerRecovery` (#457): the banner's Check Again, Open Settings and Switch.
    /// `state` (ADR 0016): the host's per-agent state object for this agent; nil keeps one with the view.
    public init(
        session: AgentSession, activity: AgentActivity, onReturn: (() -> Void)? = nil,
        wantsFocus: Bool = false, hasSurfaceFocus: Bool = true, onFocusGained: (() -> Void)? = nil,
        draft: String = "", onDraftChange: @escaping (String) -> Void = { _ in },
        limitAccountName: String? = nil, accountChoices: [AccountPickerEntry] = [],
        onSwitchAccount: ((AccountID?) -> Void)? = nil, onOpenURL: @escaping (URL) -> Void = { _ in },
        onOpenTasks: ((String?) -> Void)? = nil,
        statusBar: StatusBarModel.Input? = nil, slot: (@MainActor () -> SlotStatus?)? = nil,
        context: (@MainActor () -> ContextUsage?)? = nil,
        onPick: ((AgentSettings) async -> Void)? = nil,
        onOpenTerminal: (() -> Void)? = nil, onClear: (() async throws -> Void)? = nil,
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
        spawnApprovals: [SpawnApprovalRequest] = [],
        onAnswerSpawn: (@MainActor (String, SpawnApprovalAnswer) async throws -> Void)? = nil,
        heldMessages: [HeldSessionMessage] = [],
        onAnswerHeld: (@MainActor (String, Bool) async throws -> Void)? = nil,
        spawnBudget: Int = SpawnBudget.defaultMax, hostName: String? = nil,
        onFixModel: ((ModelProblemFix.Action) -> Void)? = nil
    ) {
        self.onFixModel = onFixModel
        self.spawnBudget = spawnBudget
        self.hostName = hostName
        self.spawnApprovals = spawnApprovals
        self.onAnswerSpawn = onAnswerSpawn
        self.heldMessages = heldMessages
        self.onAnswerHeld = onAnswerHeld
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
        self.onOpenTerminal = onOpenTerminal
        self.onClear = onClear
        self.sessionHooks = sessionHooks
        self.limitAccountName = limitAccountName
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
        self.onReturn = onReturn
    }

    /// The gauge menu's facts and commands (#935). Failures go to the toast: a command sent from here is not the composer's.
    private var contextActions: ContextActions {
        let info = ProviderInfo.effective(provider)
        let toast = surface.toast
        let session = session
        let onClear = onClear
        return ContextActions(
            providerListsCommands: info.slashCommands,
            known: SlashCommandSource.known(
                live: ComposerState.liveCommands(session.slashCommands, providerSlashCommands: info.slashCommands),
                project: projectCommands, host: hostCommands),
            canClear: onClear != nil,
            disabled: AgentSurfaceRules.composerDisabled(mode: activity.mode, block: providerBlock),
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
            phase: facts.phase, hasItems: facts.hasItems, isTurnActive: activity.isTurnActive, mode: activity.mode
        )
        VStack(spacing: 0) {
            if activity.mode == .terminal { HandoffBanner(onReturn: onReturn) }
            if let providerBlock {
                ProviderUnavailableBanner(
                    block: providerBlock,
                    recovery: providerRecovery,
                    onNewSession: onNewSessionInstead.map { open in
                        { [session] in open(AgentSurfaceRules.newSessionPrompt(in: session.conversation)) }
                    },
                    onArchive: onArchiveInstead
                )
                // Throwaway per-agent leaves (ADR 0016): a Check Again result or a Switch confirmation is the agent's.
                .id(session.agentID)
            }
            if showsEmptyState {
                AgentEmptyState()
            } else {
                AgentTranscriptSection(
                    session: session, activity: activity, providerBlock: providerBlock, state: surface,
                    queue: queueActions, fork: forkAction, linkPreviewer: linkPreviewer,
                    pendingQuestionHost: PendingQuestionHost(
                        session: session, composerFocused: composerFocused, surfaceHasFocus: hasSurfaceFocus,
                        onFocusGained: onFocusGained, spawnAnswer: onAnswerSpawn, heldAnswer: onAnswerHeld,
                        spawnBudget: spawnBudget, hostName: hostName,
                        shortcutOwner: PendingQuestionInsertion.shortcutOwner(
                            requests: facts.pendingRequests, spawns: spawnApprovals, held: heldMessages)
                    ),
                    spawnApprovals: onAnswerSpawn == nil ? [] : spawnApprovals,
                    heldMessages: onAnswerHeld == nil ? [] : heldMessages
                )
            }
            Group { pendingRequests(facts.pendingRequests) }.id(session.agentID)
            #if os(iOS)
            if let onAnswerSpawn {
                // This session's agents asking to start a child (#699): the person answers here, oldest first.
                ForEach(spawnApprovals) { request in
                    SpawnApprovalRow(
                        request: request, bodyMaxHeight: PendingRequestLayout.bodyMaxHeight(surfaceHeight: surfaceHeight, requests: facts.pendingRequests.count + spawnApprovals.count),
                        answer: onAnswerSpawn
                    )
                    .id(request.id)
                    .agentBlockInset()
                    .contentColumn()
                }
            }

            if let onAnswerHeld {
                // Messages this session's agents sent that the hop guard holds (#701): the person releases or drops them here.
                ForEach(heldMessages) { message in
                    HeldMessageRow(
                        message: message, bodyMaxHeight: PendingRequestLayout.bodyMaxHeight(surfaceHeight: surfaceHeight, requests: facts.pendingRequests.count + heldMessages.count),
                        answer: onAnswerHeld
                    )
                    .id(message.id)
                    .agentBlockInset()
                    .contentColumn()
                }
            }
            #endif
            if let limit = LimitBannerModel.bannerLimit(for: activity) {
                LimitBanner(
                    limit: limit, accountName: limitAccountName, accountChoices: accountChoices,
                    onSwitchAccount: onSwitchAccount, onOpenURL: onOpenURL,
                    usageURL: LimitBannerModel.usageURL(for: provider)
                )
                .contentColumn()  // no state of its own: kept across agents (its account menu is an AppKit pop-up, #794)
            }
            if let onFixModel, let problem = ModelProblemBannerModel.bannerProblem(for: activity) {
                ModelProblemBanner(
                    problem: problem, providerName: ProviderDisplay.name(for: provider),
                    models: ProviderChoices(provider: provider).models(catalog: statusBar?.catalog ?? []), onFix: onFixModel
                )
                .contentColumn()
                .transition(.opacity)
            }
            if let startError {
                Text(startError)
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .agentBlockInset()
                    .padding(.vertical, Spacing.xs)
                    .contentColumn()
                    .transition(.opacity)
                    .accessibilityIdentifier("composer-start-error")
            }
            Composer(
                session: session, isTurnActive: activity.isTurnActive, focus: shown.focus($composerFocused, for: session.agentID),
                disabled: AgentSurfaceRules.composerDisabled(mode: activity.mode, block: providerBlock),
                initialText: draft, onSend: { [surface] in surface.follow(); onSent() }, onDraftChange: onDraftChange,
                statusBar: statusBar, onPick: onPick, onOpenTerminal: onOpenTerminal, onClear: onClear,
                sessionHooks: composerSessionHooks, model: surface.composer,
                projectCommands: projectCommands, hostCommands: hostCommands, providerID: providerID,
                providerSlashCommands: ProviderInfo.effective(provider).slashCommands, attachments: attachments,
                commandDetails: commandDetails,
                typeAhead: true,
                typeAheadKeptDigits: PendingShortcuts.keptDigits(pending: facts.pendingRequests, surfaceHasFocus: hasSurfaceFocus),
                typeAheadClaimsClicks: PendingShortcuts.claimsClicks(pendingRequests: facts.pendingRequests.count, surfaceHasFocus: hasSurfaceFocus),
                surfaceHasFocus: hasSurfaceFocus, commandUsage: commandUsage, onSlashCommandUsed: onSlashCommandUsed,
                meetsTranscript: startError == nil && LimitBannerModel.bannerLimit(for: activity) == nil
            )
            // A click in the composer chooses it even when `composerFocused` doesn't change (the field already first
            // responder while this surface wasn't the chosen one).
            .simultaneousGesture(TapGesture().onEnded { onFocusGained?() })
            .contentColumn()
            if activity.mode != .terminal, let statusBar, let onPick {
                // Kept across agents (its menus are AppKit pop-ups): per-agent state in `surface.statusBar` (#794).
                StatusBar(input: statusBar, slot: slot, context: context, onPick: onPick, state: surface.statusBar,
                          tasksChip: AgentTasksChip(session: session, provider: provider, onOpenTasks: onOpenTasks),
                          contextActions: contextActions)
                    .contentColumn()
            } else {
                // No status bar: the chip keeps its own trailing line (none without a chip).
                AgentTasksChip(session: session, provider: provider, onOpenTasks: onOpenTasks, standalone: true).contentColumn()
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: startError)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: activity.modelProblem)
        .overlay(alignment: .bottom) { ActionToast(model: surface.toast).padding(.bottom, Spacing.xl) }
        // The height the surface is offered, not what its children add up to: measuring an overflowing stack would raise
        // the cap that made it overflow.
        .frame(minHeight: 0, maxHeight: .infinity)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { surfaceHeight = $0 }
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
        .onChange(of: EmptyStateChange(agent: session.agentID, shows: showsEmptyState)) { old, new in
            // A fresh agent invites its first prompt: put the cursor where it is typed. Not an agent switch of a kept
            // surface to one already empty (that would take the window's focus).
            if new.shows, old.agent == new.agent { composerFocused = true }
        }
        .onChange(of: facts.pendingRequests.first?.id) { old, new in
            // The composer usually keeps focus after sending, which would leave ⏎ / ⌘⌫ unreachable.
            let sending = attachments?.draft.sendingText ?? surface.composer.sendingText
            let text = surface.composer.text(in: composerTarget)
            if PendingShortcuts.shouldResignComposerFocus(previousFirst: old, currentFirst: new, text: text, sending: sending) {
                composerFocused = false
            }
        }
        .overlay {
            if facts.phase == .loading && !facts.hasItems { DelayedProgressView() }
        }
        .environment(\.providerInfo, provider)
        #if os(macOS)
        .environment(\.composerTypeAheadLink, typeAheadLink)
        #endif
        .environment(\.linkPreviewer, linkPreviewer)
        .environment(\.transcriptFiles, files)
        .sheet(item: viewing) { item in
            if let files { ImageViewerSheet(item: item, files: files) }
        }
        .environment(\.attachmentPreviews, attachments?.previews)
        .environment(\.transcriptAttachments, transcriptAttachmentsHolder.resolve(agent: session.agentID, input: attachments))
        .environment(\.openTask, TasksGating.gated(onOpenTasks.map { open in { key in open(key) } }, provider: provider))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-surface")
    }

    /// The pending-request cards pinned over the composer (`PendingQuestionInsertion.pinned`: on the Mac questions are
    /// transcript rows, #939): throwaway per-agent leaves (ADR 0016, `.id` by the caller). `index` counts every pending
    /// request, so only the oldest binds keys wherever it shows.
    @ViewBuilder
    private func pendingRequests(_ requests: [PermissionRequest]) -> some View {
        let pinned = Set(PendingQuestionInsertion.pinned(requests).map(\.id))
        ForEach(Array(requests.enumerated()).filter { pinned.contains($0.element.id) }, id: \.element.id) { index, request in
            PendingRequestView(
                request: request,
                draft: session.questionDraftBinding(for: request),
                isResponding: session.respondingTo.contains(request.id),
                // Only the oldest request answers to ⏎ / ⌘⌫, and not while the person is typing in the composer.
                bindsShortcuts: PendingShortcuts.binds(index: index, composerFocused: composerFocused, surfaceHasFocus: hasSurfaceFocus),
                bodyMaxHeight: PendingRequestLayout.bodyMaxHeight(surfaceHeight: surfaceHeight, requests: pinned.count + (onAnswerSpawn == nil ? 0 : spawnApprovals.count))
            ) { decision in
                Task { await session.respond(to: request.id, decision: decision) }
            }
            // A click on the request chooses this surface, so its keys bind (as a click in the composer does).
            .simultaneousGesture(TapGesture().onEnded { onFocusGained?() })
            .agentBlockInset()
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

    /// Fork from Here on this surface's agent; none while the conversation is in a terminal (read-only), the provider can't
    /// fork, or the host offers none. The revision follows the running turn, so cells refresh when a turn starts or ends.
    private var forkAction: ForkAction? {
        guard let onFork, AgentSurfaceRules.offersFork(mode: activity.mode, provider: provider, block: providerBlock) else { return nil }
        return ForkAction(perform: onFork, revision: AgentSurfaceRules.forkRevision(isTurnActive: activity.isTurnActive))
    }

    /// The session commands the composer runs: `/fork` only where Fork from Here is offered.
    private var composerSessionHooks: SessionSlashHooks {
        sessionHooks.offering(fork: AgentSurfaceRules.offersFork(mode: activity.mode, provider: provider, block: providerBlock))
    }

    /// Where this agent's composer text lives and is written (`ComposerModel.Target`).
    private var composerTarget: ComposerModel.Target {
        ComposerModel.Target(draft: attachments?.draft, initialText: draft, write: onDraftChange)
    }

    /// A queued message's Edit, Cancel and Send now, on this surface's agent. Edit puts the taken text in the composer
    /// (after anything typed while it was answered) and focuses it; a message already dispatched is taken as nil and
    /// changes nothing.
    private var queueActions: QueueActions {
        // Locked = nothing can be sent: a terminal hand-off or an unavailable provider (#235); the actions say which.
        let locked = AgentSurfaceRules.composerDisabled(mode: activity.mode, block: providerBlock)
        let surface = self.surface
        let edit = AgentSurfaceRules.queueEditState(composerEmpty: surface.composer.isEmpty, locked: locked)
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
                let locked = AgentSurfaceRules.composerDisabled(mode: activity.mode, block: providerBlock)
                guard AgentSurfaceRules.queueEditState(composerEmpty: surface.composer.isEmpty, locked: locked).canEdit else { return }
                Task {
                    guard surface.insert(taking: await session.takeQueued(id), in: target) else { return }
                    focus.wrappedValue = true
                }
            },
            canEdit: edit.canEdit, locked: locked, revision: edit.revision
        )
        actions.offersEdit = Composer.hasField
        return actions
    }
}

/// Whether the shown agent's empty state shows, with the agent (a kept surface's switch is no change of it).
struct EmptyStateChange: Equatable {
    let agent: AgentID
    let shows: Bool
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
    static func showsEmptyState(phase: AgentSession.Phase, hasItems: Bool, isTurnActive: Bool, mode: AgentMode) -> Bool {
        phase == .live && !hasItems && !isTurnActive && mode != .terminal
    }

    /// What Retry sends: the last top-level prompt's text with its attachments (number and id; the daemon fills `info`).
    static func retryPrompt(in conversation: Conversation) -> (text: String, attachments: [PromptAttachment])? {
        guard let message = conversation.lastPromptMessage else { return nil }
        return (message.text, (message.attachments ?? []).map { PromptAttachment(number: $0.number, id: $0.id) })
    }

    /// A terminal-mode conversation is read-only: no Retry on its transcript.
    static func canRetry(mode: AgentMode) -> Bool { mode != .terminal }

    /// Why the composer can't send (#235): a terminal hand-off first (it also hides Interrupt), else an unavailable provider.
    static func composerDisabled(mode: AgentMode, block: ProviderBlock?) -> ComposerDisabledReason? {
        if mode == .terminal { return .terminal }
        return block == nil ? nil : .providerUnavailable
    }

    /// Retry sends a prompt: never on a terminal conversation, nor while the provider can't run.
    static func canRetry(mode: AgentMode, block: ProviderBlock?) -> Bool { block == nil && canRetry(mode: mode) }

    /// Fork runs the provider's binary: none while it can't run (#235), else `offersFork(mode:provider:)`.
    static func offersFork(mode: AgentMode, provider: ProviderInfo?, block: ProviderBlock?) -> Bool {
        block == nil && offersFork(mode: mode, provider: provider)
    }

    /// New Session…'s opening prompt: the conversation's last top-level prompt (loaded items only), else empty.
    static func newSessionPrompt(in conversation: Conversation) -> String { conversation.lastPrompt ?? "" }

    /// Fork is offered only on a rendered conversation (in a terminal hand-off the transcript is read-only and its turns
    /// aren't tracked: the daemon refuses the fork, `inTerminal`) and when the provider can fork (`effective` capability).
    static func offersFork(mode: AgentMode, provider: ProviderInfo?) -> Bool {
        mode != .terminal && ProviderInfo.effective(provider).fork
    }

    /// What Fork's revision follows: whether a turn is running (the last reply only becomes a fork point when it ends).
    static func forkRevision(isTurnActive: Bool) -> Int { isTurnActive ? 1 : 0 }

    /// A queued message's Edit is offered only on an empty composer (it would overwrite a draft otherwise) and never while
    /// sending is locked (terminal hand-off or unavailable provider; nor is Send now). The revision follows both inputs
    /// (each lock reason its own bit), so the transcript refreshes its cells exactly when Edit or Send now (or the reason
    /// they show) changes.
    static func queueEditState(composerEmpty: Bool, locked: ComposerDisabledReason?) -> (canEdit: Bool, revision: Int) {
        let lockBits = switch locked {
        case .terminal: 2
        case .providerUnavailable: 4
        case nil: 0
        }
        return (composerEmpty && locked == nil, (composerEmpty ? 1 : 0) | lockBits)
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
        pending.first?.id == requestID && binds(index: 0, composerFocused: composerFocused, surfaceHasFocus: surfaceHasFocus)
    }

    /// The bare digits type-ahead (#600) leaves to the oldest request's card: 1 to this, while a question's card binds
    /// them (the focused surface): its options and Other, of the longest question (the shown one is the card's state).
    /// Every other key types, and sending declines the card (#930).
    static func keptDigits(pending: [PermissionRequest], surfaceHasFocus: Bool) -> Int {
        guard surfaceHasFocus, let most = pending.first?.questions?.map(\.options.count).max() else { return 0 }
        return min(most + 1, 9)
    }

    /// A transcript click moves the keys to the field (#889) unless a pending card, itself in the transcript, binds them.
    static func claimsClicks(pendingRequests: Int, surfaceHasFocus: Bool) -> Bool {
        pendingRequests == 0 || !surfaceHasFocus
    }

    /// A request became the oldest pending one (first appearance or a new first id): free the shortcuts, unless the
    /// person is mid-message (#930: the next digit would answer the card). `sending`: the text of a send in flight, which
    /// stays in the field until the daemon answers.
    static func shouldResignComposerFocus<ID: Equatable>(previousFirst: ID?, currentFirst: ID?, text: String, sending: String?) -> Bool {
        currentFirst != nil && currentFirst != previousFirst && (ComposerState.isEmpty(text) || text == sending)
    }
}
