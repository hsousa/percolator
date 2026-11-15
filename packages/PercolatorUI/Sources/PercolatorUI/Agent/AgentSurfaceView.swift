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
    let onPick: ((AgentSettings) async -> Void)?
    let onOpenTerminal: (() -> Void)?
    let onClear: (() async throws -> Void)?
    let projectCommands: [String]?
    let hostCommands: [String]
    let providerID: String
    let commandDetails: [String: SlashCommandDetail]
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The composer's field is first responder (both ways; a plain Bool: `ComposerTextView.focus`).
    @State private var composerFocused = false
    #if os(macOS)
    /// The transcript's view for the composer's type-ahead (#600): text there redirects to this composer only.
    @State private var typeAheadLink = ComposerTypeAheadLink()
    #endif
    /// Bumped on every send from here so the transcript re-pins to the bottom.
    @State private var followRequest = 0
    /// The composer holds no text (it reports it): a queued message's Edit is offered only then.
    @State private var composerEmpty = true
    /// The surface's height: a pending request's body scrolls past a share of it (#583).
    @State private var surfaceHeight = 0.0
    /// A queued message's text taken back by Edit, for the composer to put in.
    @State private var composerInsertion: ComposerInsertion?
    /// The transcript's attachment thumbnails and Quick Look for this agent (one per surface: the table compares identity).
    @State private var transcriptAttachmentsHolder = TranscriptAttachmentsHolder()
    /// The transcript's rows, rebuilt per publish only where the conversation changed (#628).
    @State private var transcript = IncrementalTranscript(showingActivity: true)

    /// The usage limit banner: `limitAccountName` names the limited account when it isn't Default (see
    /// `LimitBannerModel.accountName`), `accountChoices` are the accounts the session can switch to
    /// (`LimitBannerModel.switchChoices`; a started session's switch asks first in the host; empty hides Switch account, as does a nil `onSwitchAccount`), and
    /// `onOpenURL` opens Get more usage's page (the app decides whether it really opens). `onOpenTasks` opens the Tasks
    /// tab, with a task selected when given a key (nil hides the tasks chip and "Open in Tasks").
    /// The status bar under the composer shows `statusBar` (nil hides it, as does terminal mode) and sends its picks to
    /// `onPick`, which surfaces a refusal itself (the Mac app puts it in the window's alert).
    /// `slot` (read by the status bar itself, so a queue push re-runs only it) replaces `statusBar.slot` when given.
    /// `onOpenTerminal` runs `/terminal` and the unknown-command notice's action; `onClear` runs `/clear` (a throw is shown
    /// inline in the composer); nil hides/sends those commands as prompts. `projectCommands` (the project's last known slash
    /// commands, united with the agent's own) and `hostCommands` (used while both are empty) feed the composer's known
    /// list (`SlashCommandSource.known`, #197). `commandDetails` (the provider's descriptions and argument hints by name)
    /// fill the slash popover's footer and decide whether a pick runs or only completes.
    /// `startError` (why the session's first prompt couldn't start) shows above the composer; `onSent` runs on every
    /// prompt sent from the composer (the host clears the error then). `provider` is what gates the tasks chip, the turn
    /// cost and the usage link (`ProviderInfo.effective`: nil is Claude's capabilities). `linkPreviewer` gives transcript links
    /// a preview card on click (nil: links only open). `onFork` opens the fork sheet for a reply; nil hides Fork (the
    /// provider can't fork). `attachments` gives the composer its + menu, paste, drop and strip and the transcript its
    /// thumbnails (`\.attachmentPreviews`); nil: none (#130).
    /// `providerBlock` (#235: the agent's provider can't run on the host, `ProviderAvailability.composerBlock`) shows
    /// `ProviderUnavailableBanner` and disables send, slash commands, Retry, Fork and queue edits; Interrupt stays.
    /// `onNewSessionInstead` gets the last prompt (`""` when none); `onArchiveInstead` nil hides Archive… (the home).
    /// `providerRecovery` (#457): the banner's Check Again, Open Settings and Switch.
    public init(
        session: AgentSession, activity: AgentActivity, onReturn: (() -> Void)? = nil,
        wantsFocus: Bool = false, hasSurfaceFocus: Bool = true, onFocusGained: (() -> Void)? = nil,
        draft: String = "", onDraftChange: @escaping (String) -> Void = { _ in },
        limitAccountName: String? = nil, accountChoices: [AccountPickerEntry] = [],
        onSwitchAccount: ((AccountID?) -> Void)? = nil, onOpenURL: @escaping (URL) -> Void = { _ in },
        onOpenTasks: ((String?) -> Void)? = nil,
        statusBar: StatusBarModel.Input? = nil, slot: (@MainActor () -> SlotStatus?)? = nil,
        onPick: ((AgentSettings) async -> Void)? = nil,
        onOpenTerminal: (() -> Void)? = nil, onClear: (() async throws -> Void)? = nil,
        projectCommands: [String]? = nil, hostCommands: [String] = [], providerID: String = "claude",
        commandDetails: [String: SlashCommandDetail] = [:],
        startError: String? = nil, onSent: @escaping () -> Void = {}, provider: ProviderInfo? = nil,
        linkPreviewer: LinkPreviewer? = nil, files: TranscriptFiles? = nil,
        onFork: (@MainActor @Sendable (MessageTarget) -> Void)? = nil,
        attachments: ComposerAttachmentsInput? = nil, providerBlock: ProviderBlock? = nil,
        onNewSessionInstead: ((String) -> Void)? = nil, onArchiveInstead: (() -> Void)? = nil,
        providerRecovery: ProviderRecovery = ProviderRecovery()
    ) {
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
        self.startError = startError
        self.onSent = onSent
        self.onOpenTasks = onOpenTasks
        self.statusBar = statusBar
        self.slot = slot
        self.onPick = onPick
        self.onOpenTerminal = onOpenTerminal
        self.onClear = onClear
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

    public var body: some View {
        let conversation = session.conversation
        let showsEmptyState = AgentSurfaceRules.showsEmptyState(
            phase: session.phase, hasItems: !conversation.items.isEmpty, isTurnActive: activity.isTurnActive, mode: activity.mode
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
            }
            if showsEmptyState {
                AgentEmptyState()
            } else {
                TranscriptView(
                    rows: transcript.rows(for: session, activity: activity),
                    isTurnActive: activity.isTurnActive,
                    retry: AgentSurfaceRules.canRetry(mode: activity.mode, block: providerBlock) ? retry(for: conversation) : nil,
                    hasMore: session.hasMore,
                    isLoadingOlder: session.isLoadingOlder,
                    loadOlder: { [session] in await session.loadOlder() },
                    followRequest: followRequest
                )
                .transformEnvironment(\.messageActionContext) { [queue = queueActions, fork = forkAction] context in
                    context.queue = queue
                    context.fork = fork
                }
                .overlay { LinkHoverBubbleLayer(hover: linkPreviewer?.hover) }
            }
            TodoStrip(
                items: TodoState.current(in: conversation), chip: TasksGating.gated(TasksChipModel(tasks: conversation.tasks), provider: provider),
                onOpenTasks: TasksGating.gated(onOpenTasks.map { open in { open(nil) } }, provider: provider))
            .contentColumn()
            ForEach(Array(conversation.pendingRequests.enumerated()), id: \.element.id) { index, request in
                PendingRequestView(
                    request: request,
                    draft: session.questionDraftBinding(for: request),
                    isResponding: session.respondingTo.contains(request.id),
                    // Only the oldest request answers to ⏎ / ⌘⌫, and not while the person is typing in the composer.
                    bindsShortcuts: PendingShortcuts.binds(index: index, composerFocused: composerFocused, surfaceHasFocus: hasSurfaceFocus),
                    bodyMaxHeight: PendingRequestLayout.bodyMaxHeight(
                        surfaceHeight: surfaceHeight, requests: conversation.pendingRequests.count)
                ) { decision in
                    Task { await session.respond(to: request.id, decision: decision) }
                }
                // A click on the request chooses this surface, so its keys bind (as a click in the composer does).
                .simultaneousGesture(TapGesture().onEnded { onFocusGained?() })
                .padding(.horizontal, AgentSurfaceRules.blockInset)
                .contentColumn()
            }
            if let limit = LimitBannerModel.bannerLimit(for: activity) {
                LimitBanner(
                    limit: limit, accountName: limitAccountName, accountChoices: accountChoices,
                    onSwitchAccount: onSwitchAccount, onOpenURL: onOpenURL,
                    usageURL: LimitBannerModel.usageURL(for: provider)
                )
                .contentColumn()
            }
            if let startError {
                Text(startError)
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AgentSurfaceRules.blockInset)
                    .padding(.vertical, Spacing.xs)
                    .contentColumn()
                    .transition(.opacity)
                    .accessibilityIdentifier("composer-start-error")
            }
            Composer(
                session: session, isTurnActive: activity.isTurnActive, focus: $composerFocused,
                disabled: AgentSurfaceRules.composerDisabled(mode: activity.mode, block: providerBlock),
                initialText: draft, onSend: { followRequest += 1; onSent() }, onDraftChange: onDraftChange,
                statusBar: statusBar, onPick: onPick, onOpenTerminal: onOpenTerminal, onClear: onClear,
                insertion: composerInsertion, onEmptyChange: { composerEmpty = $0 },
                projectCommands: projectCommands, hostCommands: hostCommands, providerID: providerID,
                providerSlashCommands: ProviderInfo.effective(provider).slashCommands, attachments: attachments,
                commandDetails: commandDetails,
                typeAhead: PendingShortcuts.allowsTypeAhead(pendingRequests: conversation.pendingRequests.count, surfaceHasFocus: hasSurfaceFocus),
                surfaceHasFocus: hasSurfaceFocus
            )
            // A click in the composer chooses it even when `composerFocused` doesn't change (the field already first
            // responder while this surface wasn't the chosen one).
            .simultaneousGesture(TapGesture().onEnded { onFocusGained?() })
            .contentColumn()
            if activity.mode != .terminal, let statusBar, let onPick {
                StatusBar(input: statusBar, slot: slot, onPick: onPick)
                    .contentColumn()
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: startError)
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
        .task {
            // The composer exists once the view is on screen: restore the focus the person had when they left.
            guard wantsFocus else { return }
            // One turn later: set while the view is first being attached, the text field isn't in the window yet.
            try? await Task.sleep(for: .milliseconds(100))
            composerFocused = true
        }
        .onChange(of: showsEmptyState) { _, shows in
            // A fresh agent invites its first prompt: put the cursor where it is typed.
            if shows { composerFocused = true }
        }
        .onChange(of: conversation.pendingRequests.first?.id) { old, new in
            // The composer usually keeps focus after sending, which would leave ⏎ / ⌘⌫ unreachable.
            if PendingShortcuts.shouldResignComposerFocus(previousFirst: old, currentFirst: new) { composerFocused = false }
        }
        .overlay {
            if session.phase == .loading && conversation.items.isEmpty { DelayedProgressView() }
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
        .environment(\.taskKeysByToolUse, Dictionary(
            conversation.tasks.compactMap { task in task.toolUseID.map { ($0, task.key) } }, uniquingKeysWith: { _, newer in newer }
        ))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-surface")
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

    /// A queued message's Edit, Cancel and Send now, on this surface's agent. Edit puts the taken text in the composer
    /// (after anything typed while it was answered) and focuses it; a message already dispatched is taken as nil and
    /// changes nothing.
    private var queueActions: QueueActions {
        // Locked = nothing can be sent: a terminal hand-off or an unavailable provider (#235); the actions say which.
        let locked = AgentSurfaceRules.composerDisabled(mode: activity.mode, block: providerBlock)
        let edit = AgentSurfaceRules.queueEditState(composerEmpty: composerEmpty, locked: locked)
        return QueueActions(
            sendNow: { [session] id in
                followRequest += 1
                Task { await session.sendNow(id) }
            },
            cancel: { [session] id in Task { await session.cancelQueued(id) } },
            edit: { [session] id in
                // Re-checked when clicked: a cell may still show an Edit enabled a frame before the composer had text.
                let locked = AgentSurfaceRules.composerDisabled(mode: activity.mode, block: providerBlock)
                guard AgentSurfaceRules.queueEditState(composerEmpty: composerEmpty, locked: locked).canEdit else { return }
                Task {
                    let taken = await session.takeQueued(id)
                    guard let insertion = AgentSurfaceRules.insertion(taking: taken, after: composerInsertion) else { return }
                    composerInsertion = insertion
                    composerFocused = true
                }
            },
            canEdit: edit.canEdit, locked: locked, revision: edit.revision
        )
    }

    private func retry(for conversation: Conversation) -> (() -> Void)? {
        guard let prompt = AgentSurfaceRules.retryPrompt(in: conversation) else { return nil }
        return {
            followRequest += 1
            Task { await session.send(prompt.text, attachments: prompt.attachments) }
        }
    }
}

enum AgentSurfaceRules {
    /// The horizontal inset of the blocks between the transcript and the composer (todo strip, pending requests, limit
    /// banner), so their content lines up.
    static let blockInset = Spacing.xxl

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
    /// when the message was already dispatched or gone; otherwise the taken text with the next serial, so the same text
    /// taken twice still applies (the composer puts it after anything typed meanwhile, `ComposerState.text(afterTaking:)`,
    /// and its attachments back in the strip, `ComposerAttachmentFlow.restore`).
    static func insertion(taking taken: QueueTaken?, after previous: ComposerInsertion?) -> ComposerInsertion? {
        guard let taken else { return nil }
        return ComposerInsertion(serial: (previous?.serial ?? 0) + 1, text: taken.text, attachments: taken.attachments ?? [])
    }
}

enum PendingShortcuts {
    /// Only the oldest request, not while the person types in the composer, and only on the window's focused surface
    /// (bare keys are window shortcuts: a terminal or another agent in the same window must keep them).
    static func binds(index: Int, composerFocused: Bool, surfaceHasFocus: Bool) -> Bool {
        index == 0 && !composerFocused && surfaceHasFocus
    }

    /// Type-ahead into the composer (#600) is off while the oldest request's bare keys (digits, ⏎) are bound: only on the
    /// focused surface (elsewhere they aren't, and a key focusing the composer gives the surface focus with the keys unbound).
    static func allowsTypeAhead(pendingRequests: Int, surfaceHasFocus: Bool) -> Bool {
        pendingRequests == 0 || !surfaceHasFocus
    }

    /// A request became the oldest pending one (first appearance or a new first id): free the shortcuts.
    static func shouldResignComposerFocus<ID: Equatable>(previousFirst: ID?, currentFirst: ID?) -> Bool {
        currentFirst != nil && currentFirst != previousFirst
    }
}
