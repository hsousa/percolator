import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Why nothing can be sent from the composer (also locks a queued message's Edit and Send now, `QueueActions.locked`).
public enum ComposerDisabledReason: Equatable, Sendable {
    /// The agent's provider can't run on the host (#235): a running turn can still be interrupted.
    case providerUnavailable
}

/// What a bare Esc on the agent surface does (`ComposerState.escapeAction`).
enum ComposerEscape: Equatable {
    /// Not the surface's: the field's own Esc / the responder chain.
    case none
    case interrupt
    /// The window is full screen: leave it first, the turn keeps running (#895).
    case exitFullScreen
}

enum ComposerState {
    static func canSend(text: String, isSending: Bool, isDisabled: Bool = false) -> Bool {
        canSend(text: text, attachments: ComposerAttachments(), isSending: isSending, isDisabled: isDisabled)
    }

    /// Slash commands ignore attachments; otherwise sendable when ready or waiting for uploads (the press is kept).
    static func canSend(text: String, attachments: ComposerAttachments, isSending: Bool, isDisabled: Bool = false) -> Bool {
        guard !isDisabled, !isSending else { return false }
        return ComposerAttachmentFlow.press(text, attachments: attachments) != .none
    }

    /// Retry beside a send that failed not connected (#989): whenever Send could go (it sends what the refusal put back).
    static func offersRetry(
        sendNotConnected: Bool, text: String, attachments: ComposerAttachments, isSending: Bool, isDisabled: Bool = false
    ) -> Bool {
        sendNotConnected && canSend(text: text, attachments: attachments, isSending: isSending, isDisabled: isDisabled)
    }

    /// A text change dismisses the notice, except an emptied field (sent) and the change the notice came with (`heldFor`:
    /// the text an attach or Edit left, raised together with its notice).
    static func dismissesNotice(newText: String, heldFor: String?) -> Bool { !newText.isEmpty && newText != heldFor }

    /// Esc interrupts wherever Interrupt shows, as the CLI's does: in the field, a bare Esc the slash popover leaves
    /// (`handleSlashKey` first: an open popover only closes). In a full-screen window that Esc leaves full screen
    /// instead (#895); the next one interrupts. Where Esc wouldn't interrupt, full screen changes nothing.
    static func escapeAction(_ key: ComposerKey, isTurnActive: Bool, windowFullScreen: Bool) -> ComposerEscape {
        guard key == .escape, isTurnActive else { return .none }
        return windowFullScreen ? .exitFullScreen : .interrupt
    }

    /// Esc outside the field (transcript, empty space) is a window shortcut, bound only on the window's focused surface
    /// (another agent or a terminal in the window keeps it) and never while the field has focus (its own Esc goes through
    /// the popover first).
    static func bindsEscapeShortcut(isTurnActive: Bool, fieldFocused: Bool, surfaceHasFocus: Bool) -> Bool {
        isTurnActive && !fieldFocused && surfaceHasFocus
    }

    /// ⌘⇧M is bound where there is a settings chip, on the field or the window's focused surface (one composer a window).
    static func bindsSettingsShortcut(hasChip: Bool, fieldFocused: Bool, surfaceHasFocus: Bool) -> Bool {
        hasChip && (fieldFocused || surfaceHasFocus)
    }

    /// What the field becomes once a command run with `ranWith` finishes: emptied only while it still holds that text; nil
    /// keeps whatever the person typed (or deleted) meanwhile.
    static func draftAfterCommand(current: String, ranWith: String) -> String? { current == ranWith ? "" : nil }

    /// What the field and the stored draft become once `sent` was sent: emptied only while the field still holds it (what
    /// was typed during the send stays); nil keeps it.
    static func draftAfterSend(current: String, sent: String) -> String? { draftAfterCommand(current: current, ranWith: sent) }

    /// While a turn runs, Send shows beside Interrupt once there is something to send: the daemon queues it, so the mouse
    /// can queue as Return does.
    static func showsSendWhileBusy(text: String, isTurnActive: Bool) -> Bool { isTurnActive && !isEmpty(text) }

    /// Whether the composer draws at all: always with a field or a toolbar row. Without either only while it has
    /// something to offer or say: Stop, a notice or a failure.
    static func showsCapsule(hasField: Bool, hasToolbar: Bool = false, isTurnActive: Bool, hasMessage: Bool) -> Bool {
        hasField || hasToolbar || isTurnActive || hasMessage
    }

    /// The bubble's toolbar row has something to draw (#1071): Send (with a field), the toolbar, `+` or Stop; a bubble
    /// without any shows no blank row under its notice.
    static func showsToolbarRow(hasField: Bool, hasToolbar: Bool, canAttach: Bool, isTurnActive: Bool) -> Bool {
        hasField || hasToolbar || canAttach || isTurnActive
    }

    /// Nothing but whitespace: nothing a queued message's Edit would overwrite.
    static func isEmpty(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The agent's own reported commands, only while its provider has slash commands (a provider without them may
    /// still report a list, which must not make its `/word`s prompts).
    static func liveCommands(_ live: [String], providerSlashCommands: Bool) -> [String] {
        providerSlashCommands ? live : []
    }

    /// The field once a queued message's text is taken back into it: the text alone in an empty field; after whatever
    /// was typed while the take was answered, with a blank line between, so nothing is lost.
    static func text(afterTaking taken: String, current: String) -> String {
        isEmpty(current) ? taken : current + "\n\n" + taken
    }

    /// The field once a panel's `composer.insert` (#1425) lands: the text alone in an empty field; else after whatever is
    /// there, on the same line (a space between unless the field already ends in whitespace).
    static func text(appending inserted: String, current: String) -> String {
        if isEmpty(current) { return inserted }
        return current.last?.isWhitespace == true ? current + inserted : current + " " + inserted
    }
}

/// What the composer sends to and reads from (#866): an agent's `AgentSession`, or New Session's stand-in, which creates the
/// session instead (no turn to interrupt, no failure, no live commands).
@MainActor protocol ComposerAgent: AnyObject {
    /// The agent the attachment strip reads previews for (none without attachments).
    var agentID: AgentID { get }
    var slashCommands: [String] { get }
    var failure: String? { get }
    /// `failure` is a send that failed because the host isn't linked (#989): the composer offers Retry.
    var sendNotConnected: Bool { get }
    /// The request a message typed now would decline (#930), read when Send is pressed.
    var pendingRequestID: String? { get }
    /// True when it was sent (the composer then empties a text that still holds it). `delivery`: into the running turn when
    /// the agent takes it there, or after it (#1512).
    func sendTyped(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery) async -> Bool
    func interrupt() async
}

extension AgentSession: ComposerAgent {}

/// What ↑/↓ read and do for the prompt history (#613), from the host: read at the key press, never in a body (the
/// surface body never reads the conversation).
struct ComposerHistorySource {
    /// The agent's sent prompts, newest first (`Conversation.promptHistory`).
    var prompts: @MainActor () -> [String]
    /// The daemon holds older conversation than is loaded.
    var hasOlder: @MainActor () -> Bool = { false }
    /// Loads an older page; true when it did.
    var loadOlder: @MainActor () async -> Bool = { false }
    /// The queued prompt ↑ on an empty composer takes first (`AgentSurfaceRules.queuedForHistory`); nil: none.
    var newestQueued: @MainActor () -> String? = { nil }
    /// The queue row's Edit of a queued prompt.
    var takeQueued: @MainActor (String) -> Void = { _ in }
}

/// Text the host puts into the composer (a queued message's Edit, a panel's `composer.insert`), applied once by
/// `ComposerModel.restore`.
struct ComposerInsertion: Equatable {
    var text: String
    /// The taken prompt's attachments (with info), restored into the strip (#130).
    var attachments: [PromptAttachment] = []
    /// A panel's insert (#1425): joined on the same line (`ComposerState.text(appending:)`), not after a blank line.
    var inline = false

    /// A panel's `composer.insert`: its text, or its file as one chip (renumbered into the strip by the draft).
    static func panel(_ insert: PanelComposerInsert) -> ComposerInsertion {
        switch insert.content {
        case .text(let text):
            return ComposerInsertion(text: text, inline: true)
        case .attachment(let info):
            let attachment = PromptAttachment(number: 1, id: info.id, info: info)
            return ComposerInsertion(text: ComposerAttachments.tokenText(1, kind: info.kind), attachments: [attachment], inline: true)
        }
    }

    /// The field with `taken` added after `current`, by this insertion's rule.
    func joined(_ taken: String, after current: String) -> String {
        inline ? ComposerState.text(appending: taken, current: current) : ComposerState.text(afterTaking: taken, current: current)
    }
}

/// The glass bubble pinned under the transcript (#1071): notice, failure and attachment strip, the multiline field, then
/// one toolbar row: `+` · settings chip · live status (`ComposerToolbar`) · Stop · Send. Send (return; shift-return for a
/// newline) is dimmed, never hidden, while there is nothing to send; while a turn runs Stop shows, with Send beside it once
/// there is text (the daemon queues what is sent meanwhile).
///
/// A `/word` first goes through `SlashCommandPlan`: `/model`, `/effort`, `/permissions` (validated against the toolbar's
/// input, sent to its `onPick`), `/clear` (`onClear`) and `/archive`, `/rename`, `/diff`, `/fork` (`sessionHooks`) run here; a command claude lists — the agent's united
/// with the caller's `projectCommands`, else its `hostCommands` — is a prompt; any other `/word` is sent after an inline notice. A capability whose hook
/// is nil sends its command as a prompt.
struct Composer: View {
    let session: any ComposerAgent
    /// From the daemon (`AgentActivity`): Interrupt shows while a turn runs (Send beside it only with text).
    let isTurnActive: Bool
    /// The field is first responder, both ways (`ComposerTextView.focus`: a plain Bool, not `FocusState`).
    let focus: Binding<Bool>
    /// Why nothing can be sent from here (an unavailable provider); nil: enabled.
    var disabled: ComposerDisabledReason?
    var isDisabled: Bool { disabled != nil }
    /// Called as a prompt is sent, before the daemon echoes it.
    var onSend: () -> Void = {}
    /// Reports the unsent text (debounced while typing, at once when emptied or on disappear) so the caller can keep it as a draft.
    var onDraftChange: (String) -> Void = { _ in }
    /// The toolbar row's settings and live status; its input is what `/model`, `/effort` and `/permissions` validate
    /// against and its `onPick` runs them. Nil: no toolbar, and those commands are sent as prompts.
    var toolbar: ComposerToolbar?
    var statusBar: StatusBarModel.Input? { toolbar?.input }
    var onPick: ((AgentSettings) async -> Void)? { toolbar?.onPick }
    /// `/clear`; a throw is shown inline.
    var onClear: (() async throws -> Void)?
    /// `/archive`, `/rename`, `/diff` and `/fork`.
    var sessionHooks = SessionSlashHooks()
    /// The agent's per-agent state (#792): text without a draft, selection, notice, sends, slash popover, draft write.
    let model: ComposerModel
    /// The host's stored text: the field's text until the model or the draft holds one.
    let initialText: String
    /// The project's last known commands, united with the agent's own (#197).
    var projectCommands: [String]?
    /// The host's commands, known only while the agent's and the project's lists are both empty (#197).
    var hostCommands: [String] = []
    /// The agent's provider id, which the popover marks non-native commands with.
    var providerID = "claude"
    /// The provider has slash commands: without them the agent's own reported list is ignored too.
    var providerSlashCommands = true
    /// The provider's descriptions and argument hints by command name (`DaemonStore.slashCommandDetails`); a missing
    /// entry has none. The composer's own commands describe themselves (`SlashNativeDetails`).
    var commandDetails: [String: SlashCommandDetail] = [:]
    /// How often each command ran on the host (`DaemonStore.slashCommandUsageByProvider`, #824): the popover ranks the most
    /// used first. Decayed to now as the rows are built.
    var commandUsage: [String: SlashCommandUse] = [:]
    /// A send ran a slash command (`SlashCommandPlan.usedCommand`): the host counts it. Nil counts nothing.
    var onSlashCommandUsed: ((String) -> Void)?
    /// Printable keys typed while nothing that takes keys has focus go to the field (#600; `ComposerTextView.typeAhead`).
    var typeAhead = false
    /// Type-ahead leaves bare digits up to this one to a question card (#930, `PendingShortcuts.keptDigits`).
    var typeAheadKeptDigits = 0
    /// Off while a pending card binds keys: a click on it must not move the keys to the field (#930).
    var typeAheadClaimsClicks = true
    /// The agent surface has its window's focus (empty-space keys come here only then).
    var surfaceHasFocus = false
    /// The transcript scrolls right above the field, nothing stacked between (`ComposerMetrics.topPadding`).
    var meetsTranscript = false
    /// ↑/↓ through the agent's prompts and queue (#613); nil: the arrows only move the caret.
    var history: ComposerHistorySource?
    /// A message sent now goes into the running turn (#1512): Send's menu and ⌥Return offer to send it after the turn.
    var choosesDelivery = false
    /// New Session's: ⌘Return and Send's menu start it without opening it. Needs a draft (`ComposerDraft.SendTerms`).
    var startsInBackground = false
    /// Attachments (#130); nil: no + menu, paste, drop or strip.
    let attachmentsInput: ComposerAttachmentsInput?
    // Only state that is the same for every agent (ADR 0016); per-agent state is `model`'s.
    /// Image attachments' local thumbnails for their chips, by number (`loadChipThumbnails`): a cache keyed by its input.
    @State var chipThumbnails: [Int: ComposerChipThumbnails.Entry] = [:]
    @State var canPasteImage = false
    @State var dropTargeted = false
    /// Where the slash popover is placed by. `body` reads them only while it shows (#1676): they change with every step of
    /// a region's resize, and would run the whole composer again.
    @State var slashFrames = ComposerSlashFrames()
    /// The field's last measurement of the token's `/` (`ComposerTextView.onAnchor`, field coordinates); used only while it
    /// matches the current token (`SlashAnchorRules.anchor`).
    @State var slashAnchorReport: ComposerAnchor?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.providerInfo) private var providerInfo
    @Environment(\.composerProbe) private var probe

    init(
        session: any ComposerAgent, isTurnActive: Bool, focus: Binding<Bool>, disabled: ComposerDisabledReason? = nil,
        initialText: String = "", onSend: @escaping () -> Void = {}, onDraftChange: @escaping (String) -> Void = { _ in },
        toolbar: ComposerToolbar? = nil,
        onClear: (() async throws -> Void)? = nil,
        sessionHooks: SessionSlashHooks = SessionSlashHooks(), model: ComposerModel,
        projectCommands: [String]? = nil, hostCommands: [String] = [], providerID: String = "claude",
        providerSlashCommands: Bool = true, attachments: ComposerAttachmentsInput? = nil,
        commandDetails: [String: SlashCommandDetail] = [:], typeAhead: Bool = false, typeAheadKeptDigits: Int = 0,
        typeAheadClaimsClicks: Bool = true, surfaceHasFocus: Bool = false,
        commandUsage: [String: SlashCommandUse] = [:], onSlashCommandUsed: ((String) -> Void)? = nil,
        meetsTranscript: Bool = false, history: ComposerHistorySource? = nil, choosesDelivery: Bool = false,
        startsInBackground: Bool = false
    ) {
        self.startsInBackground = startsInBackground
        self.choosesDelivery = choosesDelivery
        self.meetsTranscript = meetsTranscript
        self.history = history
        self.commandDetails = commandDetails
        self.commandUsage = commandUsage
        self.onSlashCommandUsed = onSlashCommandUsed
        self.typeAhead = typeAhead
        self.typeAheadKeptDigits = typeAheadKeptDigits
        self.typeAheadClaimsClicks = typeAheadClaimsClicks
        self.surfaceHasFocus = surfaceHasFocus
        self.session = session
        self.isTurnActive = isTurnActive
        self.focus = focus
        self.disabled = disabled
        self.onSend = onSend
        self.onDraftChange = onDraftChange
        self.toolbar = toolbar
        self.onClear = onClear
        self.sessionHooks = sessionHooks
        self.model = model
        self.initialText = initialText
        self.projectCommands = projectCommands
        self.hostCommands = hostCommands
        self.providerID = providerID
        self.providerSlashCommands = providerSlashCommands
        self.attachmentsInput = attachments
    }

    /// Where this agent's text lives and is written: the draft, else the model (from `initialText`); `onDraftChange`.
    var target: ComposerModel.Target { ComposerModel.Target(draft: draft, initialText: initialText, write: onDraftChange) }
    /// The model string the field shows (`[Image #n]` tokens).
    var text: String { model.text(in: target) }
    /// The field's caret/selection (model offsets), which finds the `/command` token being typed anywhere in the prompt (#269).
    var selection: ComposerSelection { model.selection(in: text) }
    var notice: ComposerNotice? { model.notice }
    private var emptyReport: ComposerEmptyReport {
        ComposerEmptyReport(model: ComposerModelIdentity(model), empty: ComposerState.isEmpty(text))
    }

    /// The field's bindings: every edit goes through the model, never an `onChange` here (a kept composer would take an
    /// agent switch for an edit).
    var textBinding: Binding<String> {
        Binding(get: { text }, set: { [model, target] in model.setText($0, in: target) })
    }

    var selectionBinding: Binding<ComposerSelection> {
        Binding(get: { selection }, set: { [model, target] in model.setSelection($0, in: target) })
    }

    /// The window's draft for this agent (attachments, kept press), outliving this view; nil without attachments.
    var draft: ComposerDraft? { attachmentsInput?.draft }
    var attachments: ComposerAttachments { draft?.attachments ?? ComposerAttachments() }
    /// A send in flight here or in the draft, or a press the draft keeps.
    private var isBusy: Bool { model.isSending || draft?.isBusy == true }
    /// The source tag's provider name: the host's display name for `providerID`, else Claude's built-in or the id itself.
    private var providerName: String {
        if let providerInfo, providerInfo.id.rawValue == providerID { return ProviderDisplay.name(for: providerInfo) }
        return providerID == ProviderID.claude.rawValue ? ProviderDisplay.name(for: nil) : providerID
    }

    private var hasSettingsCommands: Bool { toolbar != nil }

    private var knownCommands: [String] {
        SlashCommandSource.known(
            live: ComposerState.liveCommands(session.slashCommands, providerSlashCommands: providerSlashCommands),
            project: projectCommands, host: hostCommands)
    }

    /// The composer's own commands it can run now.
    private var nativeCommands: [String] {
        SlashCommandRouter.availableNames(hasStatus: hasSettingsCommands, canClear: onClear != nil, sessionCommands: sessionHooks.commands)
    }

    /// What the field tints as it is typed (#1712).
    var tintedCommands: KnownCommands { KnownCommands(names: Set(knownCommands), builtIn: Set(nativeCommands)) }

    /// The `/command` token under the caret, anywhere in the prompt (`SlashCommands.token`).
    private var slashToken: SlashToken? { SlashCommands.token(in: text, selection: selection) }

    /// The popover's rows (and the token they complete) while it shows: the field is enabled, the caret is in a
    /// `/command` token, something matches, no answering notice is up and Esc wasn't pressed on this text and token.
    private var slashState: (rows: [SlashRow], token: SlashToken)? {
        guard !isDisabled, !ComposerNotice.hidesSlashPopover(notice), let token = slashToken else { return nil }
        let rows = SlashPopoverRules.rows(
            for: token.query, provider: providerID, commands: knownCommands,
            native: nativeCommands,
            details: commandDetails, usage: commandUsage.mapValues { $0.score(at: .now) })
        let key = SlashDismissal(text: text, range: token.range)
        return SlashPopoverRules.visible(rows, at: key, dismissed: model.slashDismissed).map { ($0, token) }
    }

    var slashRows: [SlashRow]? { slashState?.rows }

    /// `slashState` for the body, counted as one `view.body` run (#638: 0 while a reply streams).
    private func bodySlashState() -> (rows: [SlashRow], token: SlashToken)? {
        Perf.client.emitEvent(Perf.Name.viewBody, "composer")
        return slashState
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = probe?.bodies += 1
        let state = bodySlashState()
        // The popover isn't drawn here: the capsule hands it, with the global frames it is placed by, to the agent surface,
        // which floats it from a full-size layer (`SlashPopoverLayer`). Showing it never resizes or moves the composer. It
        // follows the token's `/` (#280): the field measures that character while the popover shows; until a measurement
        // for this token and text arrives the anchor is `pending` and the layer draws nothing (never a frame at a wrong spot).
        let anchorOffset = state.map { SlashAnchorRules.offset(of: $0.token, in: text) }
        let anchor = anchorOffset.map { SlashAnchorRules.anchor(for: slashAnchorReport, offset: $0, in: text) }
            .map { $0.offsetBy(dx: slashFrames.field.minX, dy: slashFrames.field.minY) } ?? .pending
        let drawn = ComposerState.showsCapsule(
            hasField: Self.hasField, hasToolbar: toolbar != nil, isTurnActive: isTurnActive,
            hasMessage: notice != nil || session.failure != nil)
        attachmentHandling(Group { if drawn { capsule(slashAnchor: anchorOffset) } })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { slashFrames.capsule = $0 }
            .preference(key: SlashPopoverRequestKey.self, value: state.map { state in
                SlashPopoverRequest(
                    capsule: slashFrames.capsule, field: slashFrames.field, anchor: anchor, rows: state.rows, providerName: providerName,
                    highlighted: SlashPopoverRules.highlightedIndex(model.slashHighlightID, in: state.rows),
                    onHover: { [model] in model.slashHighlightID = $0 }, onPick: { pickSlash($0) })
            })
            .padding(.horizontal, ComposerMetrics.capsulePadding)
            .padding(.top, ComposerMetrics.topPadding(meetsTranscript: meetsTranscript))
            .padding(.bottom, ComposerMetrics.capsulePadding)
            // A draft's sends run their after-send step from the draft (`ComposerDraft.Hooks.didSend`, #800), shown or not.
            // The draft changed its own text (a stored attach, a kept press's send): a text change for the notice and popover.
            .onChange(of: draft.map { ComposerDraftState(draft: $0, value: $0.text) }) { old, new in
                if let old, let new, old.draft === new.draft, old.value != new.value { model.draftTextChanged(to: new.value) }
            }
            // Text the model didn't write (the host's stored text, a draft's own change) told to the model it shows: keyed
            // by the model too, so a composer handed another agent reports for it even when both hold text (#794).
            .onChange(of: emptyReport, initial: true) { _, report in report.model.model.noteEmpty(report.empty) }
            // The agent changed under a kept composer: the previous agent's pending draft write lands on it now, and its
            // picker or Quick Look ends.
            .onChange(of: ComposerModelIdentity(model)) { old, _ in
                old.model.flushDraftWrite()
                old.model.endPresentations()
            }
            .onDisappear {
                model.flushDraftWrite(orWriting: target)
                model.endPresentations()
            }
    }

    /// Retry beside a send that failed not connected (#989).
    private var offersRetry: Bool {
        ComposerState.offersRetry(
            sendNotConnected: session.sendNotConnected, text: text, attachments: attachments, isSending: isBusy, isDisabled: isDisabled)
    }

    /// The glass bubble: notice, failure, attachment strip, field, then the toolbar row.
    private func capsule(slashAnchor: Int?) -> some View {
        dropHandling(VStack(alignment: .leading, spacing: ComposerMetrics.inputGap) {
            if let notice {
                ComposerNoticeView(notice: notice, onChoose: { apply($0.settings) })
                    .transition(.opacity)
            }
            if let failure = session.failure {
                HStack(spacing: Spacing.s) {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.statusError)
                    if offersRetry {
                        Button(String(localized: "Retry", bundle: #bundle)) { send() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .accessibilityIdentifier("composer-retry")
                            .transition(.opacity)
                    }
                }
            }
            if let input = attachmentsInput, !attachments.isEmpty {
                AttachmentStrip(
                    agent: session.agentID, attachments: attachments, text: text, previews: input.previews,
                    source: { item in item.token.flatMap { input.draft.uploads.source(of: $0) } },
                    image: { item in item.token.flatMap { input.draft.uploads.images[$0] } },
                    sizeMenu: { item in
                        AttachmentSizeMenu.make(
                            item: item, image: item.token.flatMap { input.draft.uploads.images[$0] },
                            canResize: input.draft.canResize(item.number))
                    },
                    onClick: clickAttachment, onRemove: removeAttachment, onMissing: markMissing,
                    onResize: { number, preset in input.draft.resize(number, to: preset) })
                    .transition(.opacity)
            }
            if Self.hasField { field(slashAnchor: slashAnchor) }
            if hasToolbarRow { toolbarRow }
        }
        .padding(Spacing.l)
        .glassEffect(.regular, in: .rect(cornerRadius: 20)))
        // Outside the glass, so the capsule's height eases with the strip instead of jumping while the strip slides.
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: notice)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: isTurnActive)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsSendWhileBusy)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: attachments.isEmpty)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: offersRetry)
        .overlay { dropTarget }
        .overlay {
            if dropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 20).strokeBorder(Color.accentColor, lineWidth: 2)
                    Text("Drop to attach", bundle: .module)
                        .font(.headline).padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                        .background(.regularMaterial, in: .capsule)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: dropTargeted)
        .background { escapeShortcut }
        .background { settingsShortcut }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer")
    }

    private var hasToolbarRow: Bool {
        ComposerState.showsToolbarRow(hasField: Self.hasField, hasToolbar: toolbar != nil, canAttach: attachmentsInput != nil, isTurnActive: isTurnActive)
    }

    /// `+` · settings · live status · Stop · Send. The toolbar takes the width the buttons leave and shrinks to it
    /// (`ComposerToolbarLadder`); the buttons never go.
    private var toolbarRow: some View {
        HStack(spacing: ComposerMetrics.inputGap) {
            if attachmentsInput != nil { attachMenu }
            // Equal by data: a keystroke rebuilds the row but never re-runs the toolbar's body. `minWidth: 0`: past the
            // ladder's last step the row overflows inside the bubble, never widening the composer (and with it the whole
            // agent surface, centred past the screen's edge on a folded foldable's cover screen).
            if let toolbar {
                toolbar.equatable().frame(minWidth: 0, maxWidth: .infinity)
            } else {
                Spacer(minLength: 0)
            }
            if isTurnActive {
                Button(action: interrupt) {
                    Label { Text("Interrupt", bundle: .module) } icon: { Image(systemName: "stop.fill") }
                        .composerCircle()
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.body.weight(.semibold))
                .keyboardShortcut(".", modifiers: .command)
                .help(Text("Interrupt (Esc)", bundle: .module))
                .accessibilityIdentifier("composer-interrupt")
                .transition(.opacity.combined(with: .scale))
            }
            if Self.hasField && (!isTurnActive || showsSendWhileBusy) {
                sendButton.transition(.opacity.combined(with: .scale))
            }
        }
    }

    private func interrupt() { Task { await session.interrupt() } }

    /// An Esc the field's slash popover left: interrupts a running turn or leaves full screen (true), else the field's
    /// own (false).
    func handleEscape(_ key: ComposerKey) -> Bool {
        perform(ComposerState.escapeAction(
            key, isTurnActive: isTurnActive, windowFullScreen: PlatformServices.keyWindowIsFullScreen))
    }

    /// Esc outside the field: bound only where it interrupts, so it always does something.
    private func escapeOutsideField() { _ = handleEscape(.escape) }

    private func perform(_ action: ComposerEscape) -> Bool {
        switch action {
        case .none: return false
        case .interrupt: interrupt()
        case .exitFullScreen: PlatformServices.exitKeyWindowFullScreen()
        }
        return true
    }

    /// Esc on the focused surface outside the field (`ComposerState.bindsEscapeShortcut`): an invisible button holding the
    /// window shortcut (the visible Interrupt keeps ⌘.).
    private var escapeShortcut: some View {
        let binds = ComposerState.bindsEscapeShortcut(
            isTurnActive: isTurnActive, fieldFocused: focus.wrappedValue, surfaceHasFocus: surfaceHasFocus)
        return Button(action: escapeOutsideField) { EmptyView() }
            .buttonStyle(.plain)
            .keyboardShortcut(binds ? KeyboardShortcut(.escape, modifiers: []) : nil)
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// ⌘⇧M opens the settings menu (#1072), from the field or the focused surface.
    private var settingsShortcut: some View {
        let binds = ComposerState.bindsSettingsShortcut(
            hasChip: toolbar?.showsSettings == true, fieldFocused: focus.wrappedValue, surfaceHasFocus: surfaceHasFocus)
        return Button { toolbar?.state.requestMenu() } label: { EmptyView() }
            .buttonStyle(.plain)
            .keyboardShortcut(binds ? KeyboardShortcut("m", modifiers: [.command, .shift]) : nil)
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// ⇧⇥ in the field (#1072) cycles the permission mode; false leaves the key to the field (focus moves back).
    func handleModeKey(_ key: ComposerKey) -> Bool {
        guard key == .backTab, !isDisabled, let toolbar else { return false }
        return toolbar.cycleMode()
    }

    private var showsSendWhileBusy: Bool { ComposerState.showsSendWhileBusy(text: text, isTurnActive: isTurnActive) }

    /// Send: accent-tinted glass circle, dimmed (never hidden) while there is nothing to send, so nothing moves while typing; beside
    /// Stop while a turn runs and there is text (the daemon queues it). While a press waits for uploads it shows a spinner
    /// (and can't be pressed again); a send under way shows in the transcript, not here.
    private var sendButton: some View {
        let enabled = ComposerState.canSend(text: text, attachments: attachments, isSending: isBusy, isDisabled: isDisabled)
        return Button { send() } label: {
            Label { Text("Send", bundle: .module) } icon: {
                if draft?.showsProgress == true {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.up")
                }
            }
            // Prominent glass: the accent tints the circle's glass (the other buttons' plain glass), lighter while dimmed.
            .composerCircle(.regular.tint(Color.accentColor.opacity(enabled ? 1 : 0.4)).interactive(enabled))
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.body.weight(.semibold)).foregroundStyle(.white)
        .disabled(!enabled)
        .help(sendHelp)
        .accessibilityIdentifier("composer-send")
        // Right-click, or a long press on iOS (#1512).
        .contextMenu {
            if startsInBackground {
                Button { send(inBackground: true) } label: {
                    Label { Text("Start in Background", bundle: .module) } icon: { Image(systemName: "rectangle.stack.badge.plus") }
                }
                .disabled(!enabled)
                .accessibilityIdentifier("composer-start-in-background")
            }
            if choosesDelivery {
                Button { send(.afterTurn) } label: { Label { Text("Send after this turn", bundle: .module) } icon: { Image(systemName: "clock") } }
                    .disabled(!enabled)
                    .accessibilityIdentifier("composer-send-after-turn")
            }
        }
    }

    private var sendHelp: Text {
        if startsInBackground { return Text("Start (Return), or start in the background (Command-Return)", bundle: .module) }
        return choosesDelivery
            ? Text("Send (Return), or after this turn (Option-Return)", bundle: .module) : Text("Send (Return)", bundle: .module)
    }

    /// ⌘Return in New Session: what Return does (a popover row still to complete first), started in the background. False
    /// anywhere else.
    func handleBackgroundKey(_ key: ComposerKey) -> Bool {
        guard key == .commandReturn, startsInBackground else { return false }
        if !handleSlashKey(.returnKey, inBackground: true) { send(inBackground: true) }
        return true
    }

    /// ⌥Return (#1512): sends after the running turn where that is a choice; false leaves the key to the field.
    func handleAfterTurnKey(_ key: ComposerKey) -> Bool {
        guard key == .optionReturn, choosesDelivery, SlashPopoverRules.submitsOnReturn(popoverShowing: slashRows != nil) else { return false }
        send(.afterTurn)
        return true
    }

    /// A key the field hands over (`ComposerKey`: bare, no marked text; the field adds Shift-Return's line itself): ↑/↓
    /// move the popover's highlight (wrapping, announced), Tab and Return complete the highlighted row (`pickSlash`, never
    /// a run; Return on a row the typed word names in full sends instead: nothing to complete), Esc dismisses it until the text or the caret's token changes (`SlashPopoverRules.keyAction`). False (the
    /// field's own behaviour) while no popover shows.
    func handleSlashKey(_ key: ComposerKey, inBackground: Bool = false) -> Bool {
        let state = slashState
        let rows = state?.rows ?? []
        let highlighted = SlashPopoverRules.highlightedIndex(model.slashHighlightID, in: rows)
        let exact = rows.indices.contains(highlighted) && rows[highlighted].matchTier == .exact
        switch SlashPopoverRules.keyAction(key, rowCount: rows.count, highlighted: highlighted, highlightedIsExact: exact) {
        case .ignore: return false
        case .highlight(let index):
            model.slashHighlightID = rows[index].id
            AccessibilityNotification.Announcement("/" + rows[index].name).post()
        case .complete(let index): pickSlash(rows[index])
        case .send: send(inBackground: inBackground)
        case .dismiss: if state != nil { model.dismissSlash(in: target) }
        }
        return true
    }

    /// A history key (#613) the popover left: steps through the agent's prompts (`ComposerHistory`), else false (the caret
    /// moves).
    func handleHistoryKey(_ key: ComposerKey) -> Bool {
        guard case let .history(older, caret) = key, let history, !isDisabled else { return false }
        return Self.stepHistory(
            older: older, caret: caret, source: history, model: model, target: target, pickerOpen: slashRows != nil,
            holdsAttachments: !attachments.isEmpty)
    }

    /// One history step on `model`; `.loadOlder` loads a page and steps again while the text is unchanged.
    @discardableResult
    static func stepHistory(
        older: Bool, caret: ComposerCaretEdge, source: ComposerHistorySource, model: ComposerModel, target: ComposerModel.Target,
        pickerOpen: Bool = false, holdsAttachments: Bool = false, loads: Bool = true
    ) -> Bool {
        let current = model.text(in: target)
        let step = if older {
            model.history.older(
                current: current, caret: caret, entries: source.prompts(), newestQueued: source.newestQueued(),
                hasOlder: loads && source.hasOlder(), pickerOpen: pickerOpen, holdsAttachments: holdsAttachments)
        } else {
            model.history.newer(current: current, caret: caret, pickerOpen: pickerOpen, holdsAttachments: holdsAttachments)
        }
        switch step {
        case .ignore: return false
        case .stay: return true
        case .show(let text):
            model.setText(text, in: target)
            model.setSelection(.end(of: text), in: target)
            // A recalled `/command` doesn't open the popover over it: the arrows go on through the history.
            model.dismissSlash(in: target)
        case .takeQueued(let id): source.takeQueued(id)
        case .loadOlder:
            Task {
                guard await source.loadOlder(), model.text(in: target) == current else { return }
                stepHistory(older: true, caret: caret, source: source, model: model, target: target, loads: false)
            }
        }
        return true
    }

    /// Replaces the caret's token with `/name ` (`SlashPopoverRules.pick`, the caret after it). Never runs: the person
    /// adds arguments or sends with a second Return (the space ends the token, so the popover is gone by then).
    private func pickSlash(_ row: SlashRow) {
        guard let token = slashToken else { return }
        let pick = SlashPopoverRules.pick(row, token: token, in: text)
        model.setText(pick.text, in: target)
        model.setSelection(ComposerSelection(insertionPoint: pick.caret, in: pick.text), in: target)
    }

    func send(_ delivery: PromptDelivery = .now, inBackground: Bool = false) {
        guard ComposerState.canSend(text: text, attachments: attachments, isSending: isBusy, isDisabled: isDisabled) else { return }
        let prompt = text
        let known = knownCommands
        let action = SlashCommandPlan.action(
            for: prompt, known: known,
            status: hasSettingsCommands ? statusBar.map { StatusBarModel($0, now: .now) } : nil,
            canClear: onClear != nil, sessionCommands: sessionHooks.commands)
        if let used = SlashCommandPlan.usedCommand(for: prompt, known: known, action: action) { onSlashCommandUsed?(used) }
        switch action {
        case .send:
            model.notice = nil
            sendOrWait(prompt, delivery, inBackground: inBackground)
        case .sendWithNotice(let name):
            model.notice = .unknownCommand(name)
            sendOrWait(prompt, delivery, inBackground: inBackground)
        case .reject(let message):
            model.notice = .invalid(message)
        case .choose(let command, let choices):
            model.notice = .choices(command: command, choices)
        case .apply(let settings):
            apply(settings)
        case .clear:
            model.run(typed: prompt, in: target) { [onClear] in try await onClear?() }
        case .archive:
            model.notice = nil
            sessionHooks.archive?()
            model.clear(ifStill: prompt, in: target)
        case .openDiff:
            model.notice = nil
            sessionHooks.openDiff?()
            model.clear(ifStill: prompt, in: target)
        case .rename(let title):
            model.run(typed: prompt, in: target) { [rename = sessionHooks.rename] in try await rename?(title) }
        case .fork:
            model.run(typed: prompt, in: target) { [fork = sessionHooks.fork] in try await fork?() }
        }
    }

    /// Sends `prompt` with `outgoing` from this agent's model (`ComposerModel.send`): its answer lands on this agent
    /// whichever the composer shows by then.
    func sendPrompt(_ prompt: String, attachments outgoing: [PromptAttachment], _ delivery: PromptDelivery, inBackground: Bool) {
        model.send(
            prompt, attachments: outgoing, delivery: delivery, inBackground: inBackground, session: session, in: target, onSend: onSend)
    }

    /// A validated settings pick (typed or chosen): `onPick` surfaces a refusal itself, so the draft clears either way (unless
    /// the person typed something else meanwhile).
    private func apply(_ settings: AgentSettings) {
        model.run(typed: text, in: target) { [onPick] in await onPick?(settings) }
    }
}

/// A draft's value (send count, text) with the draft it belongs to, held (an identifier of a freed draft could be
/// reused): a kept composer shown another agent's draft sees no send and no edit.
struct ComposerDraftState<Value: Equatable>: Equatable {
    let draft: ComposerDraft
    let value: Value

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.draft === rhs.draft && lhs.value == rhs.value }
}

/// A composer model by identity: changes when the composer is handed another agent's model.
struct ComposerModelIdentity: Equatable {
    let model: ComposerModel

    init(_ model: ComposerModel) { self.model = model }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.model === rhs.model }
}

/// Whether the text a composer shows for a model is empty, per model (#794).
struct ComposerEmptyReport: Equatable {
    let model: ComposerModelIdentity
    let empty: Bool
}

extension View {
    /// One `ComposerMetrics.buttonSide` glass circle for the toolbar row's icon buttons (`+`, Stop, Send; #1071). Goes on
    /// the button's LABEL: outside the button the frame is not clickable (only the glyph is).
    func composerCircle(_ glass: Glass = .regular.interactive()) -> some View {
        frame(width: ComposerMetrics.buttonSide, height: ComposerMetrics.buttonSide)
            .contentShape(.circle)
            .glassEffect(glass, in: .circle)
    }
}

extension EnvironmentValues {
    /// Set by tests only.
    @Entry var composerProbe: ComposerProbe?
}

/// What tests count (#1676): the composer bodies run.
@MainActor final class ComposerProbe {
    var bodies = 0
}

/// The global frames the slash popover is placed by.
@Observable @MainActor final class ComposerSlashFrames {
    /// The glass capsule's, which the surface floats the popover above.
    var capsule: CGRect = .zero
    /// The field's: the popover's token anchor is reported in it (an attach button may precede it).
    var field: CGRect = .zero
}
