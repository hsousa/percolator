#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing

@testable import PercolatorUI

/// The composer around its chip field (#270): model-offset selection ↔ `String.Index`, slash tokens, attach/restore carets,
/// key routing, chip styles, paste target, disabled dimming.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerWiringTests {
    // MARK: Selection conversion

    @Test func selectionConvertsToIndicesAndBack() {
        let text = "👨‍👩‍👧 hi\nthere [Image #1]"
        let family = "👨‍👩‍👧".utf16.count
        let start = text.index(text.startIndex, offsetBy: 2) // after "👨‍👩‍👧 "
        let end = text.index(start, offsetBy: 4) // "hi\nt"
        let selection = ComposerSelection(start..<end, in: text)
        #expect(selection.range == (family + 1)..<(family + 5))
        #expect(selection.indexRange(in: text) == start..<end)
        let caret = ComposerSelection(insertionPoint: text.endIndex, in: text)
        #expect(caret.range == text.utf16.count..<text.utf16.count)
        #expect(caret.indexRange(in: text) == text.endIndex..<text.endIndex)
        #expect(ComposerSelection.end(of: text) == caret)
    }

    @Test func offsetsInsideACharacterRoundDownAndStaleOnesClamp() {
        let text = "a👨‍👩‍👧b"
        // Inside the family emoji (a surrogate half, a joiner): the character's start.
        for offset in 2...7 {
            let range = ComposerSelection(range: offset..<offset).indexRange(in: text)
            #expect(range == text.index(after: text.startIndex)..<text.index(after: text.startIndex), "offset \(offset)")
        }
        let stale = ComposerSelection(range: 40..<50).indexRange(in: text)
        #expect(stale == text.endIndex..<text.endIndex)
        let crossing = ComposerSelection(range: 0..<99).indexRange(in: text)
        #expect(crossing == text.startIndex..<text.endIndex)
    }

    // MARK: Slash tokens

    @Test func slashTokenComesFromTheModelSelection() {
        let text = "🙂 [Image #1] /co"
        #expect(SlashCommands.token(in: text, selection: .end(of: text))?.query == "co")
        let afterSlash = text.utf16.count - 2
        #expect(SlashCommands.token(in: text, selection: ComposerSelection(range: afterSlash..<afterSlash))?.query == "")
        #expect(SlashCommands.token(in: text, selection: ComposerSelection(range: afterSlash..<text.utf16.count)) == nil)
        #expect(SlashCommands.token(in: text, selection: ComposerSelection(range: 0..<0)) == nil)
        #expect(SlashCommands.token(in: text, selection: nil)?.query == "co")
    }

    @Test func aPickSetsTheCaretAfterTheCompletion() throws {
        let text = "👍 /co later"
        let caret = ComposerSelection(range: 6..<6) // after "👍 /co"
        let token = try #require(SlashCommands.token(in: text, selection: caret))
        let replaced = SlashCommands.replacing(token, in: text, with: "compact")
        let selection = ComposerSelection(insertionPoint: replaced.caret, in: replaced.text)
        #expect(replaced.text == "👍 /compact later")
        #expect(selection.range == 12..<12)
    }

    // MARK: Attach and restore

    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
    static let png = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")

    static func draft(text: String = "") -> ComposerDraft {
        let uploads = AttachmentUploads(agent: agent, transport: { GatedAttachmentTransport() })
        return ComposerDraft(text: text, attachments: ComposerAttachments(), uploads: uploads, hooks: DraftHost().hooks)
    }

    /// #395: a composer made after its draft took a stored attach starts from the draft's text (the token placed, the
    /// caret after it), not from the host's older stored text; without a draft the stored text is kept.
    @Test func theComposerStartsFromItsDraftsText() {
        let session = AgentSession(agent: Self.agent, source: { nil })
        let draft = Self.draft(text: "look [Image #1]")
        let input = ComposerAttachmentsInput(draft: draft, previews: nil, previewFile: { _, _ in nil })
        let composer = Composer(
            session: session, isTurnActive: false, focus: .constant(false), initialText: "look", model: ComposerModel(), attachments: input)
        #expect(composer.text == "look [Image #1]")
        #expect(composer.selection == .end(of: "look [Image #1]"))
        let plain = Composer(session: session, isTurnActive: false, focus: .constant(false), initialText: "look", model: ComposerModel())
        #expect(plain.text == "look")
    }

    /// #824: the popover ranks by the host's usage, and a send that runs a command reports it once.
    @Test func thePopoverRanksByUsageAndARunIsReported() async {
        let session = AgentSession(agent: Self.agent, source: { nil })
        let now = Date()
        let usage = ["review": SlashCommandUse(score: 3, at: now), "clear": SlashCommandUse(score: 1, at: now)]
        let ranked = Composer(
            session: session, isTurnActive: false, focus: .constant(false), initialText: "/", onClear: {}, model: ComposerModel(),
            hostCommands: ["compact", "review"], commandUsage: usage)
        #expect(ranked.slashRows?.map(\.name) == ["review", "clear", "compact"])

        var used: [String] = []
        let cleared = Composer(
            session: session, isTurnActive: false, focus: .constant(false), initialText: "/clear", onClear: {}, model: ComposerModel(),
            hostCommands: ["compact"], onSlashCommandUsed: { used.append($0) })
        cleared.send()
        #expect(used == ["clear"])
        let unknown = Composer(
            session: session, isTurnActive: false, focus: .constant(false), initialText: "/nope", model: ComposerModel(),
            hostCommands: ["compact"], onSlashCommandUsed: { used.append($0) })
        unknown.send()
        #expect(used == ["clear"], "an unknown command isn't counted")
    }

    /// #1071: the toolbar row carries the settings commands: with it `/effort` is native and runs through its `onPick`;
    /// without it the popover doesn't offer it.
    @Test func theToolbarCarriesTheSettingsCommands() async throws {
        let session = AgentSession(agent: Self.agent, source: { nil })
        final class Picks { var all: [AgentSettings] = [] }
        let picks = Picks()
        let toolbar = ComposerToolbar(
            input: ComposerToolbarHostedTests.input, onPick: { @MainActor in picks.all.append($0) }, state: StatusBarState())
        let composer = Composer(
            session: session, isTurnActive: false, focus: .constant(false), initialText: "/effort low", toolbar: toolbar,
            model: ComposerModel())
        #expect(composer.statusBar == ComposerToolbarHostedTests.input)
        composer.send()
        try #require(composer.notice == nil, "the command didn't run: \(String(describing: composer.notice))")
        #expect(await waitFor { !picks.all.isEmpty })
        #expect(picks.all.first?.effort == "low")

        let bare = Composer(session: session, isTurnActive: false, focus: .constant(false), initialText: "/eff", model: ComposerModel())
        #expect(bare.onPick == nil)
        #expect(bare.slashRows?.contains { $0.name == "effort" } != true)
    }

    // MARK: Delivery (#1512)

    /// The SwiftUI twin of a quick reply's row: the label over the text.
    @Test func aQuickReplyViewShowsItsLabelOverItsText() {
        func height(_ view: some View) -> CGFloat { NSHostingView(rootView: view.frame(width: 400)).fittingSize.height }
        #expect(height(QuickReplyView(id: "quick-reply-m", text: "Soon.")) > height(MarkdownBlock(text: "Soon.", isStreaming: true)) + Spacing.xs)
    }

    final class SendingAgent: ComposerAgent {
        let agentID = ComposerWiringTests.agent
        let slashCommands: [String] = []
        let failure: String? = nil
        let sendNotConnected = false
        let pendingRequestID: String? = nil
        var sent: [(text: String, delivery: PromptDelivery)] = []
        func sendTyped(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery) async -> Bool {
            sent.append((text, delivery))
            return true
        }
        func interrupt() async {}
    }

    /// Send goes into the running turn, ⌥Return after it; without the choice the key is the field's.
    @Test func optionReturnSendsAfterTheTurnWhereThatIsAChoice() async {
        func composer(_ agent: SendingAgent, _ text: String, choosing: Bool = true) -> Composer {
            Composer(session: agent, isTurnActive: true, focus: .constant(false), initialText: text, onClear: {}, model: ComposerModel(),
                     choosesDelivery: choosing)
        }
        let agent = SendingAgent()
        composer(agent, "now").send()
        #expect(await waitFor { agent.sent.count == 1 })
        #expect(composer(agent, "later").handleAfterTurnKey(.optionReturn))
        #expect(await waitFor { agent.sent.count == 2 })
        #expect(agent.sent.map(\.text) == ["now", "later"])
        #expect(agent.sent.map(\.delivery) == [.now, .afterTurn])
        #expect(!composer(agent, "later", choosing: false).handleAfterTurnKey(.optionReturn))
        #expect(!composer(agent, "later").handleAfterTurnKey(.returnKey))
        #expect(!composer(agent, "/cl").handleAfterTurnKey(.optionReturn), "the popover is up")
        #expect(agent.sent.count == 2)
    }

    @Test func attachPutsTheTokenAtTheConvertedCaretAndTheCaretAfterIt() throws {
        let draft = Self.draft()
        let text = "🙂 look here"
        let caret = ComposerSelection(range: 7..<7) // after "🙂 look"
        let result = draft.attach([ComposerAttachmentFlow.described(Self.png)], text: text, selection: caret.indexRange(in: text))
        #expect(result.text == "🙂 look [Image #1] here")
        let after = try #require(result.selection)
        #expect(after.range == 18..<18)
        #expect(ComposerTokenText(model: result.text).tokens.map(\.number) == [1])
        #expect(Self.styles(draft.attachments, result.text) == [1: .normal])
    }

    @Test func attachingNothingKeepsTheSelection() {
        let attached = ComposerAttachmentFlow.Attached(text: "x", caret: nil, notice: "full")
        #expect(attached.selection == nil)
    }

    @Test func restoreBringsTextChipsAndTheCaretAtTheEnd() throws {
        let draft = Self.draft()
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([7])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        let insertion = ComposerInsertion(
            text: "see [Image #1]", attachments: [PromptAttachment(number: 1, id: info.id, info: info)])
        let restored = draft.restore(insertion, text: "")
        #expect(restored.text == "see [Image #1]")
        #expect(ComposerSelection.end(of: restored.text).range == 14..<14)
        let numbers = ComposerTokenText(model: restored.text).tokens.map(\.number)
        try #require(numbers.count == 1)
        #expect(Self.styles(draft.attachments, restored.text) == [numbers[0]: .normal])
    }

    // MARK: Chip styles

    static func styles(_ attachments: ComposerAttachments, _ text: String, thumbnails: [Int: CGImage] = [:]) -> [Int: ComposerChipStyle] {
        ComposerChipStyles.styles(attachments: attachments, text: text, thumbnails: thumbnails)
    }

    @Test func chipStylesFollowItemState() throws {
        var attachments = ComposerAttachments()
        let tokens = (0..<3).map { _ in UploadToken() }
        for token in tokens { _ = attachments.add(name: "a.png", kind: .image, size: 1, token: token) }
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([2])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        attachments.apply([tokens[1]: .failed(.connectionLost), tokens[2]: .ready(info)])
        attachments.markMissing(info.id)
        let thumbnail = try #require(Self.image())
        let styles = Self.styles(attachments, "[Image #1] [Image #2] [Image #3]", thumbnails: [1: thumbnail])
        #expect(styles[1] == ComposerChipStyle(.normal, thumbnail: thumbnail))
        #expect(styles[2] == .failed)
        #expect(styles[3] == .missing)
        #expect(styles.count == 3)
    }

    @Test func aTokenWithoutAnItemIsDetachedStyled() {
        var attachments = ComposerAttachments()
        _ = attachments.add(name: "a.png", kind: .image, size: 1, token: UploadToken())
        let styles = Self.styles(attachments, "[Image #1] and a typed [Image #7] and [File #7] again")
        #expect(styles == [1: .normal, 7: .detached])
    }

    @Test func withoutAnAttachmentsInputEveryTokenIsDetachedStyled() {
        let styles = Self.styles(ComposerAttachments(), "[Image #1] [File #2]")
        #expect(styles == [1: .detached, 2: .detached])
        #expect(Self.styles(ComposerAttachments(), "plain").isEmpty)
    }

    @Test func removingTheAttachmentLeavesNoStaleStyle() throws {
        var attachments = ComposerAttachments()
        let token = UploadToken()
        _ = attachments.add(name: "a.png", kind: .image, size: 1, token: token)
        var text = "[Image #1]"
        #expect(Self.styles(attachments, text) == [1: .normal])
        // Strip ×: the item and its token leave together.
        text = attachments.remove(1, from: text)
        #expect(text.isEmpty)
        #expect(Self.styles(attachments, text).isEmpty)
        // A token typed back later is a stray one.
        #expect(Self.styles(attachments, "[Image #1]") == [1: .detached])
    }

    @Test func attachmentChangesRestyleTheExistingChips() throws {
        var attachments = ComposerAttachments()
        let token = UploadToken()
        _ = attachments.add(name: "a.png", kind: .image, size: 1, token: token)
        let text = "[Image #1]"
        let (_, field) = ComposerNSTextView.makeScrollable()
        field.setModelText(text)
        field.chipStyles = Self.styles(ComposerAttachments(), text)
        #expect(Self.chipStyles(in: field) == [.detached])
        field.chipStyles = Self.styles(attachments, text)
        #expect(Self.chipStyles(in: field) == [.normal])
        attachments.apply([token: .failed(.connectionLost)])
        field.chipStyles = Self.styles(attachments, text)
        #expect(Self.chipStyles(in: field) == [.failed])
    }

    static func chipStyles(in field: ComposerNSTextView) -> [ComposerChipStyle] {
        guard let storage = field.textStorage else { return [] }
        var found: [ComposerChipStyle] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let chip = value as? TokenAttachment { found.append(chip.style) }
        }
        return found
    }

    static func image() -> CGImage? {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return context?.makeImage()
    }

    // MARK: Keys

    @Test func keysRouteToTheSlashBranchesOnlyWhileThePopoverShows() {
        for key in [ComposerKey.up, .down, .tab, .escape, .returnKey] {
            #expect(SlashPopoverRules.keyAction(key, rowCount: 0, highlighted: 0) == .ignore, "\(key)")
        }
        #expect(SlashPopoverRules.keyAction(.up, rowCount: 3, highlighted: 0) == .highlight(2))
        #expect(SlashPopoverRules.keyAction(.down, rowCount: 3, highlighted: 2) == .highlight(0))
        #expect(SlashPopoverRules.keyAction(.down, rowCount: 3, highlighted: 0) == .highlight(1))
        #expect(SlashPopoverRules.keyAction(.tab, rowCount: 3, highlighted: 1) == .complete(1))
        #expect(SlashPopoverRules.keyAction(.returnKey, rowCount: 3, highlighted: 1) == .complete(1), "Return completes, never runs")
        #expect(SlashPopoverRules.keyAction(.returnKey, rowCount: 3, highlighted: 1, highlightedIsExact: true) == .send, "typed in full: Return sends")
        #expect(SlashPopoverRules.keyAction(.tab, rowCount: 3, highlighted: 1, highlightedIsExact: true) == .complete(1), "Tab still completes")
        #expect(SlashPopoverRules.keyAction(.softReturn, rowCount: 3, highlighted: 1, highlightedIsExact: true) == .complete(1), "on-screen Return never sends")
        #expect(SlashPopoverRules.keyAction(.softReturn, rowCount: 0, highlighted: 0) == .ignore, "no popover: a new line")
        #expect(SlashPopoverRules.keyAction(.escape, rowCount: 3, highlighted: 1) == .dismiss)
    }

    /// `Composer.handleSlashKey`'s glue (highlight id, dismissal, pick result) lives in `@State` and needs a hosted view:
    /// left to `SlashCommandsUITests`; the pure rules above are what in-process tests reach.
    @Test func shiftReturnAloneAddsALine() {
        #expect(ComposerNSTextView.insertsLineOnReturn(.shift))
        #expect(!ComposerNSTextView.insertsLineOnReturn([]))
        #expect(!ComposerNSTextView.insertsLineOnReturn([.shift, .command]))
        #expect(!ComposerNSTextView.insertsLineOnReturn([.shift, .control]))
        #expect(!ComposerNSTextView.insertsLineOnReturn(.option))
    }

    /// The field's `onSubmit` sends only while no slash popover shows.
    @Test func returnSubmitsOnlyWithoutThePopover() {
        #expect(SlashPopoverRules.submitsOnReturn(popoverShowing: false))
        #expect(!SlashPopoverRules.submitsOnReturn(popoverShowing: true))
    }

    // MARK: Disabled

    @Test func aDisabledFieldIsDimmed() {
        #expect(Composer.fieldOpacity(isDisabled: true) == 0.5)
        #expect(Composer.fieldOpacity(isDisabled: false) == 1)
    }

    @Test func thePlaceholderSaysWhyTheFieldIsDisabled() {
        #expect(Composer.placeholder(for: nil) == "Message the agent")
        #expect(Composer.placeholder(for: .providerUnavailable) == "This agent's provider isn't available")
    }

    // MARK: Layout

    /// Text sits 2 pt in, as the `TextField`'s field editor put it; the height measuring wraps at the same width.
    @Test func theFieldAndItsMeasuringKeepTheFieldEditorsPadding() throws {
        let (_, field) = ComposerNSTextView.makeScrollable()
        #expect(field.textContainer?.lineFragmentPadding == 2)
        let line = NSAttributedString(string: "abcdefghijklmnop", attributes: ComposerNSTextView.baseAttributes)
        let one = ComposerNSTextView.height(of: line, width: 1000, maxLines: 8)
        let width = ceil(line.size().width)
        #expect(ComposerNSTextView.height(of: line, width: width + 4 + 1, maxLines: 8) == one)
        #expect(ComposerNSTextView.height(of: line, width: width + 4 - 3, maxLines: 8) > one, "the padding takes room")
    }
}

/// ⌘V goes to attachments only while the composer's own chip field is first responder (#270).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerPasteTargetTests {
    static func scene() -> (root: NSView, field: ComposerNSTextView, monitor: NSView, other: ComposerNSTextView) {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let (scroll, field) = ComposerNSTextView.makeScrollable()
        scroll.frame = NSRect(x: 10, y: 10, width: 200, height: 20)
        let (otherScroll, other) = ComposerNSTextView.makeScrollable()
        otherScroll.frame = NSRect(x: 10, y: 300, width: 200, height: 20)
        let monitor = NSView(frame: scroll.frame)
        for view in [scroll, monitor, otherScroll] { root.addSubview(view) }
        return (root, field, monitor, other)
    }

    @Test func onlyTheComposersOwnFieldTakesThePaste() {
        let (root, field, monitor, other) = Self.scene()
        #expect(ComposerPasteMonitor.takesPaste(firstResponder: field, monitor: monitor))
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: other, monitor: monitor), "another composer's field")
        let plain = NSTextView(frame: NSRect(x: 10, y: 10, width: 200, height: 20))
        root.addSubview(plain)
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: plain, monitor: monitor), "a plain text view over it")
        let filter = NSTextView()
        filter.isFieldEditor = true // the Files filter's field editor
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: filter, monitor: monitor))
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: NSView(), monitor: monitor))
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: nil, monitor: monitor))
    }

    @Test func markedTextPassesThrough() {
        let (_, field, monitor, _) = Self.scene()
        field.setMarkedText("か", selectedRange: NSRange(location: 0, length: 1), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(field.hasMarkedText())
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: field, monitor: monitor))
    }

    @Test func aFieldInAnotherWindowDoesntTakeIt() {
        let (root, field, monitor, _) = Self.scene()
        let fieldWindow = Self.window()
        let monitorWindow = Self.window()
        defer {
            fieldWindow.close()
            monitorWindow.close()
        }
        fieldWindow.contentView?.addSubview(root)
        monitorWindow.contentView?.addSubview(monitor) // same frame as the field's scroll view, other window
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: field, monitor: monitor))
        fieldWindow.contentView?.addSubview(monitor)
        #expect(ComposerPasteMonitor.takesPaste(firstResponder: field, monitor: monitor), "same window takes it")
    }

    static func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
}
#endif
