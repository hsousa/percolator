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
    let onFocusGained: (() -> Void)?
    let draft: String
    let onDraftChange: (String) -> Void
    let limitAccountName: String?
    let accountChoices: [AccountPickerEntry]
    let onSwitchAccount: ((AccountID?) -> Void)?
    let onOpenURL: (URL) -> Void
    let onOpenTasks: ((String?) -> Void)?
    let statusBar: StatusBarModel.Input?
    let onPick: ((AgentSettings) async -> Void)?
    let onOpenTerminal: (() -> Void)?
    let onClear: (() async throws -> Void)?
    @FocusState private var composerFocused: Bool
    /// Bumped on every send from here so the transcript re-pins to the bottom.
    @State private var followRequest = 0

    /// The usage limit banner: `limitAccountName` names the limited account when it isn't Default (see
    /// `LimitBannerModel.accountName`), `accountChoices` are the accounts the session can switch to
    /// (`LimitBannerModel.switchChoices`; empty hides Switch account, as does a nil `onSwitchAccount`), and
    /// `onOpenURL` opens Get more usage's page (the app decides whether it really opens). `onOpenTasks` opens the Tasks
    /// tab, with a task selected when given a key (nil hides the tasks chip and "Open in Tasks").
    /// The status bar under the composer shows `statusBar` (nil hides it, as does terminal mode) and sends its picks to
    /// `onPick`, which surfaces a refusal itself (the Mac app puts it in the window's alert).
    /// `onOpenTerminal` runs `/terminal` and the unknown-command notice's action; `onClear` runs `/clear` (a throw is shown
    /// inline in the composer); nil hides/sends those commands as prompts.
    public init(
        session: AgentSession, activity: AgentActivity, onReturn: (() -> Void)? = nil,
        wantsFocus: Bool = false, onFocusGained: (() -> Void)? = nil,
        draft: String = "", onDraftChange: @escaping (String) -> Void = { _ in },
        limitAccountName: String? = nil, accountChoices: [AccountPickerEntry] = [],
        onSwitchAccount: ((AccountID?) -> Void)? = nil, onOpenURL: @escaping (URL) -> Void = { _ in },
        onOpenTasks: ((String?) -> Void)? = nil,
        statusBar: StatusBarModel.Input? = nil, onPick: ((AgentSettings) async -> Void)? = nil,
        onOpenTerminal: (() -> Void)? = nil, onClear: (() async throws -> Void)? = nil
    ) {
        self.onOpenTasks = onOpenTasks
        self.statusBar = statusBar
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
            if showsEmptyState {
                AgentEmptyState()
            } else {
                TranscriptView(
                    rows: TranscriptBuilder.rows(from: conversation, activity: activity),
                    isTurnActive: activity.isTurnActive,
                    retry: AgentSurfaceRules.canRetry(mode: activity.mode) ? retry(for: conversation) : nil,
                    hasMore: session.hasMore,
                    isLoadingOlder: session.isLoadingOlder,
                    loadOlder: { [session] in await session.loadOlder() },
                    followRequest: followRequest
                )
            }
            TodoStrip(
                items: TodoState.current(in: conversation), chip: TasksChipModel(tasks: conversation.tasks),
                onOpenTasks: onOpenTasks.map { open in { open(nil) } })
            ForEach(Array(conversation.pendingRequests.enumerated()), id: \.element.id) { index, request in
                PendingRequestView(
                    request: request,
                    isResponding: session.respondingTo.contains(request.id),
                    // Only the oldest request answers to ⏎ / ⌘⌫, and not while the person is typing in the composer.
                    bindsShortcuts: PendingShortcuts.binds(index: index, composerFocused: composerFocused)
                ) { decision in
                    Task { await session.respond(to: request.id, decision: decision) }
                }
                .padding(.horizontal, AgentSurfaceRules.blockInset)
            }
            if let limit = LimitBannerModel.bannerLimit(for: activity) {
                LimitBanner(
                    limit: limit, accountName: limitAccountName, accountChoices: accountChoices,
                    onSwitchAccount: onSwitchAccount, onOpenURL: onOpenURL
                )
            }
            Composer(
                session: session, isTurnActive: activity.isTurnActive, focus: $composerFocused, isDisabled: activity.mode == .terminal,
                initialText: draft, onSend: { followRequest += 1 }, onDraftChange: onDraftChange,
                statusBar: statusBar, onPick: onPick, onOpenTerminal: onOpenTerminal, onClear: onClear
            )
            // A click in the composer chooses it even when SwiftUI's focus state never left it (another surface took
            // first responder behind its back, e.g. the terminal opened by ⌘T), so `composerFocused` doesn't change.
            .simultaneousGesture(TapGesture().onEnded { onFocusGained?() })
            if activity.mode != .terminal, let statusBar, let onPick {
                StatusBar(input: statusBar, onPick: onPick)
            }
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
        .environment(\.openTask, onOpenTasks.map { open in { key in open(key) } })
        .environment(\.taskKeysByToolUse, Dictionary(
            conversation.tasks.compactMap { task in task.toolUseID.map { ($0, task.key) } }, uniquingKeysWith: { _, newer in newer }
        ))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent-surface")
    }

    private func retry(for conversation: Conversation) -> (() -> Void)? {
        guard let prompt = conversation.lastPrompt else { return nil }
        return {
            followRequest += 1
            Task { await session.send(prompt) }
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

    /// A terminal-mode conversation is read-only: no Retry on its transcript.
    static func canRetry(mode: AgentMode) -> Bool { mode != .terminal }
}

enum PendingShortcuts {
    static func binds(index: Int, composerFocused: Bool) -> Bool { index == 0 && !composerFocused }

    /// A request became the oldest pending one (first appearance or a new first id): free the shortcuts.
    static func shouldResignComposerFocus<ID: Equatable>(previousFirst: ID?, currentFirst: ID?) -> Bool {
        currentFirst != nil && currentFirst != previousFirst
    }
}
