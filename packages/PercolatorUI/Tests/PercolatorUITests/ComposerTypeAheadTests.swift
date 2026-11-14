#if os(macOS)
import AppKit
import Testing

@testable import PercolatorUI

/// Type-ahead into the composer (#600): which keystrokes redirect, from which first responders, and the delivery.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerTypeAheadTests {
    // MARK: Keys

    private func redirects(_ characters: String, ignoring: String? = nil, _ modifiers: NSEvent.ModifierFlags = []) -> Bool {
        ComposerTypeAhead.redirects(characters: characters, charactersIgnoringModifiers: ignoring ?? characters, modifiers: modifiers)
    }

    @Test func printableKeysRedirect() {
        for typed in ["h", "Z", "7", ".", "/", "é", "ß", "ç", "😀", "\u{00A0}"] { #expect(redirects(typed), "\(typed)") }
        #expect(redirects("H", ignoring: "h", .shift))
        #expect(redirects("å", ignoring: "a", .option))
        #expect(redirects("1", [.numericPad]))
        #expect(redirects("a", [.capsLock]))
        #expect(redirects("\u{F8FF}", ignoring: "k", [.option, .shift]), "⌥⇧K's Apple logo is a character, not a function key")
    }

    @Test func aDeadKeyRedirectsOnItsUnmodifiedCharacter() {
        #expect(ComposerTypeAhead.redirects(characters: "", charactersIgnoringModifiers: "´", modifiers: []))
        #expect(ComposerTypeAhead.redirects(characters: "", charactersIgnoringModifiers: "e", modifiers: .option))
        #expect(!ComposerTypeAhead.redirects(characters: "", charactersIgnoringModifiers: "", modifiers: []))
        #expect(!ComposerTypeAhead.redirects(characters: nil, charactersIgnoringModifiers: nil, modifiers: []))
    }

    @Test func shortcutsDoNotRedirect() {
        #expect(!redirects("c", .command), "⌘C copies the transcript selection")
        #expect(!redirects("v", .command))
        #expect(!redirects("a", [.command, .shift]))
        #expect(!redirects("\u{01}", ignoring: "a", .control))
        #expect(!redirects("å", ignoring: "a", [.option, .command]))
    }

    @Test func navigationAndControlKeysDoNotRedirect() {
        let functionKeys = [NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey,
                            NSPageUpFunctionKey, NSPageDownFunctionKey, NSHomeFunctionKey, NSEndFunctionKey, NSF1FunctionKey,
                            NSDeleteFunctionKey]
        for key in functionKeys {
            let typed = String(Character(Unicode.Scalar(UInt32(key))!))
            #expect(!redirects(typed, [.function]), "function key \(key)")
        }
        for typed in ["\t", "\u{19}", "\r", "\u{03}", "\u{1B}", "\u{7F}", "\u{08}"] {
            #expect(!redirects(typed), "control \(typed.unicodeScalars.first!.value)")
        }
        #expect(!redirects(" "), "Space scrolls the transcript")
    }

    // MARK: First responder

    private func takes(_ responder: NSResponder?, _ stand: TypeAheadStand, focused: Bool = true) -> Bool {
        ComposerTypeAhead.takesKeys(firstResponder: responder, field: stand.field, transcript: stand.transcript, surfaceHasFocus: focused)
    }

    @Test func nothingFocusedTheWindowOrEmptySpaceTakesNoKeysOnTheFocusedSurface() {
        let stand = TypeAheadStand()
        defer { stand.close() }
        #expect(takes(nil, stand))
        #expect(takes(stand.window, stand))
        #expect(takes(stand.container, stand), "a view holding the field")
        // Another surface has focus: empty space is its, not this composer's.
        #expect(!takes(nil, stand, focused: false))
        #expect(!takes(stand.window, stand, focused: false))
        #expect(!takes(stand.container, stand, focused: false))
    }

    @Test func readOnlyTextInThisSurfacesTranscriptTakesNoKeysEvenWithoutSurfaceFocus() {
        let stand = TypeAheadStand()
        defer { stand.close() }
        #expect(takes(stand.transcriptText, stand))
        #expect(takes(stand.transcriptCellView, stand), "hosted selectable text")
        // A click on transcript text records no surface focus (a terminal had it): the transcript says whose it is.
        #expect(takes(stand.transcriptText, stand, focused: false))
        let unlinked = ComposerTypeAhead.takesKeys(
            firstResponder: stand.transcriptText, field: stand.field, transcript: nil, surfaceHasFocus: true)
        #expect(!unlinked, "no transcript linked")
    }

    @Test func controlsThatTakeKeysKeepThem() {
        let stand = TypeAheadStand()
        defer { stand.close() }
        let editable = NSTextView(frame: NSRect(x: 0, y: 300, width: 100, height: 20))
        stand.cell.addSubview(editable)
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        stand.cell.addSubview(button)
        let elsewhere = NSTextView(frame: NSRect(x: 0, y: 300, width: 100, height: 20))
        elsewhere.isEditable = false
        stand.container.addSubview(elsewhere)
        #expect(!takes(editable, stand), "an editable text view (rename, find)")
        #expect(!takes(button, stand), "a focused toolbar button")
        #expect(!takes(elsewhere, stand), "read-only text outside the transcript")
        #expect(!takes(stand.field, stand), "the field itself")
        let fieldEditor = stand.window.fieldEditor(true, for: nil) as? NSTextView
        #expect(fieldEditor.map { !takes($0, stand) } ?? true)
    }

    @Test func anotherAgentsTranscriptKeepsItsKeysWhereverItLies() {
        let stand = TypeAheadStand()
        defer { stand.close() }
        // Another agent's transcript straight above this composer (main area over a bottom-panel agent), and beside it.
        for frame in [NSRect(x: 0, y: 80, width: 400, height: 100), NSRect(x: 400, y: 100, width: 300, height: 300)] {
            let other = TypeAheadStand.transcript(frame: frame)
            stand.container.addSubview(other.scroll)
            #expect(!takes(other.text, stand), "\(frame)")
            #expect(!takes(other.text, stand, focused: false), "\(frame)")
        }
    }

    @Test func aDisabledFieldAnotherWindowOrNoWindowTakesNothing() {
        let stand = TypeAheadStand()
        defer { stand.close() }
        stand.field.isEditable = false
        #expect(!takes(stand.transcriptText, stand), "disabled field")
        stand.field.isEditable = true
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let foreign = NSView()
        other.contentView?.addSubview(foreign)
        #expect(!takes(foreign, stand), "another window's view")
        stand.field.removeFromSuperview()
        #expect(!takes(nil, stand), "no window")
    }

    @Test func aSheetKeepsItsKeys() {
        let stand = TypeAheadStand()
        defer { stand.close() }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        stand.window.beginSheet(sheet, completionHandler: nil)
        defer { stand.window.endSheet(sheet) }
        #expect(stand.window.attachedSheet === sheet)
        #expect(!takes(stand.transcriptText, stand))
    }

    // MARK: Delivery

    @Test func aKeystrokeOnTranscriptTextFocusesTheFieldAndTypesAtItsCaret() throws {
        let stand = TypeAheadStand(draft: "draft")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 5, length: 0))
        stand.window.makeFirstResponder(stand.transcriptText)
        stand.transcriptText.setSelectedRange(NSRange(location: 0, length: 4))
        let monitor = stand.monitor(active: true)

        for typed in ["h", "i"] {
            let event = try stand.keyEvent(typed)
            let passed = monitor.handle(event)
            #expect(passed === event, "the event goes on")
            #expect(stand.window.firstResponder === stand.field)
            stand.window.sendEvent(passed)
        }
        #expect(stand.field.modelText == "drafthi")
    }

    @Test func aKeystrokeOnTranscriptTextTypesEvenWhenAnotherSurfaceHadFocus() throws {
        let stand = TypeAheadStand(draft: "")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.transcriptText)
        let event = try stand.keyEvent("q")
        stand.window.sendEvent(stand.monitor(active: true, surfaceHasFocus: false).handle(event))
        #expect(stand.field.modelText == "q")
    }

    @Test func aKeystrokeGoesToTheSavedCaretNotTheEnd() throws {
        let stand = TypeAheadStand(draft: "ab")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.field.setSelectedRange(NSRange(location: 1, length: 0))
        stand.window.makeFirstResponder(nil)
        let event = try stand.keyEvent("x")
        stand.window.sendEvent(stand.monitor(active: true).handle(event))
        #expect(stand.field.modelText == "axb")
    }

    @Test func excludedKeysAndRespondersPassUntouched() throws {
        let stand = TypeAheadStand(draft: "d")
        defer { stand.close() }
        let monitor = stand.monitor(active: true)
        stand.window.makeFirstResponder(stand.transcriptText)
        stand.transcriptText.setSelectedRange(NSRange(location: 0, length: 4))
        for event in [try stand.keyEvent("c", modifiers: .command), try stand.keyEvent(" "), try stand.keyEvent("\u{1B}")] {
            #expect(monitor.handle(event) === event)
            #expect(stand.window.firstResponder === stand.transcriptText, "\(event.charactersIgnoringModifiers ?? "")")
        }
        #expect(stand.transcriptText.selectedRange() == NSRange(location: 0, length: 4), "the selection stays for ⌘C")

        let editable = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        stand.container.addSubview(editable)
        stand.window.makeFirstResponder(editable)
        _ = monitor.handle(try stand.keyEvent("h"))
        #expect(stand.window.firstResponder === editable)
        #expect(stand.field.modelText == "d")
    }

    @Test func anInactiveMonitorOrAnotherWindowsEventDoesNothing() throws {
        let stand = TypeAheadStand()
        defer { stand.close() }
        stand.window.makeFirstResponder(nil)
        let monitor = stand.monitor(active: false)
        _ = monitor.handle(try stand.keyEvent("h"))
        #expect(stand.window.firstResponder !== stand.field, "inactive")

        monitor.isActive = true
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let foreign = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: other.windowNumber, context: nil,
            characters: "h", charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4))
        _ = monitor.handle(foreign)
        #expect(stand.window.firstResponder !== stand.field, "another window's keystroke")
        monitor.isActive = false
    }
}

/// A window holding a transcript (a `TranscriptTableView` in its scroll view, a cell with read-only selectable text, linked
/// to the field) above a composer field, like the agent surface.
@MainActor final class TypeAheadStand {
    let window: NSWindow
    let container: NSView
    let field: ComposerNSTextView
    let cell: NSView
    let transcriptText: NSTextView
    /// This surface's transcript (its scroll view), as the link holds it.
    let transcript: NSScrollView
    let link = ComposerTypeAheadLink()
    /// A plain view in the cell standing in for SwiftUI's hosted selectable text.
    let transcriptCellView: NSView
    private var monitors: [ComposerTypeAheadMonitor] = []

    init(draft: String = "") {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let (scroll, field) = ComposerNSTextView.makeScrollable()
        self.field = field
        scroll.frame = NSRect(x: 0, y: 20, width: 400, height: 40)
        field.loadModelText(draft)
        container.addSubview(scroll)
        let transcript = Self.transcript(frame: NSRect(x: 0, y: 80, width: 400, height: 320))
        cell = transcript.cell
        transcriptText = transcript.text
        self.transcript = transcript.scroll
        link.transcript = transcript.scroll
        transcriptCellView = NSView(frame: NSRect(x: 0, y: 40, width: 100, height: 20))
        cell.addSubview(transcriptCellView)
        container.addSubview(transcript.scroll)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    static func transcript(frame: NSRect) -> (scroll: NSScrollView, cell: NSView, text: NSTextView) {
        let scroll = NSScrollView(frame: frame)
        let table = TranscriptTableView(frame: NSRect(origin: .zero, size: frame.size))
        scroll.documentView = table
        let cell = NSView(frame: NSRect(x: 0, y: 0, width: frame.width, height: 100))
        table.addSubview(cell)
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: frame.width, height: 30))
        text.string = "Hello from the transcript"
        text.isEditable = false
        text.isSelectable = true
        cell.addSubview(text)
        return (scroll, cell, text)
    }

    func monitor(active: Bool, surfaceHasFocus: Bool = true) -> ComposerTypeAheadMonitor {
        let monitor = ComposerTypeAheadMonitor()
        monitor.field = field
        monitor.link = link
        monitor.surfaceHasFocus = surfaceHasFocus
        monitor.isActive = active
        monitors.append(monitor)
        return monitor
    }

    func keyEvent(_ characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 4))
    }

    func close() {
        for monitor in monitors { monitor.isActive = false }
        window.close()
    }
}
#endif
