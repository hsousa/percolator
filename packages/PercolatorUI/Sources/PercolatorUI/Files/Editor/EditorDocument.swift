import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// What an editor document drives: the host's text view (AppKit now, UIKit later). Called on the main actor, never
/// while the view is reporting an edit.
@MainActor
public protocol EditorTextHost: AnyObject {
    /// Apply `ops` (in order) to the shown text, then select `selection`. The scroll position stays.
    func apply(_ ops: [TextOp], selection: EditorSelection)
    /// Select `selection` (undo/redo landed).
    func select(_ selection: EditorSelection)
    /// The highlighter has colours to paint (`EditorDocument.restyle(visible:)`).
    func highlightsChanged()
    /// The language changed (#1172): every colour shown is wrong; plain text everywhere, then `highlightsChanged`.
    func highlightsReset()
    /// Scroll so the line holding `location` (UTF-16) is the first shown (a restored place, #1222).
    func scroll(toTop location: Int)
}

/// One editor view's side of an `EditorSession` (#1170): the text as the view shows it (`text`, UTF-16), its line index,
/// selection and highlighting, the strip's save timer. The view reports the person's edits (`edit`), the document hands
/// them to the session and applies everything else the session reports to the view. Two windows on one file = two
/// documents over one session. Platform-free: both hosts use it, tests drive it without a view.
@MainActor @Observable
public final class EditorDocument {
    /// What the daemon's autosave of the last edit is given before the strip says Saved: its 1 s debounce plus the write.
    public static let saveSettle: Duration = .milliseconds(1500)

    public let session: EditorSession
    public private(set) var lines: EditorLineIndex
    public private(set) var selection = EditorSelection(location: 0)
    /// The person edited the file in this view.
    public private(set) var editedHere = false
    /// An edit from this view may still be on its way to disk (`saveSettle` since the last one).
    public private(set) var savePending = false
    /// +1 per text change from elsewhere (load, another window, the agent, disk): the rendered Markdown keeps its scroll
    /// offset across them. Never the view's own edits (a keystroke must not wake that body).
    public private(set) var foreignChanges = 0
    /// The shown text; changed only by `apply` (session changes) and `edit` (the view's own).
    @ObservationIgnored public let text: NSMutableString
    @ObservationIgnored public private(set) var highlighter: EditorHighlighter
    /// What `highlighter` colours (canonical; nil = plain).
    @ObservationIgnored public private(set) var language: String?
    @ObservationIgnored public weak var host: (any EditorTextHost)?
    @ObservationIgnored private var observer: EditorObserverID?
    @ObservationIgnored private var lastEdit: TextOp?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var saveTimer: Task<Void, Never>?
    /// The first text location shown (a line start; the view reports it as it scrolls, #1222).
    @ObservationIgnored private var topLocation = 0
    /// A place to restore once the text has loaded.
    @ObservationIgnored private var pendingPlace: EditorViewPlace?
    /// An agent's range to select once the text has loaded (#1174).
    @ObservationIgnored private var pendingReveal: EditorLineRange?
    /// The selection last handed to the session (#1174): an unmoved caret isn't sent again.
    @ObservationIgnored private var reportedSelection: EditorSelection?

    public init(session: EditorSession, language: String?, clock: any Clock<Duration> = ContinuousClock()) {
        self.session = session
        self.clock = clock
        text = NSMutableString(string: session.text)
        lines = EditorLineIndex(session.text)
        highlighter = EditorHighlighter(language: language)
        self.language = Languages.canonical(language)
        observer = session.observe { [weak self] change in self?.received(change) }
        loadHighlighting()
    }

    /// Stops following the session (the view went away).
    public func close() {
        if let observer { session.removeObserver(observer) }
        observer = nil
        saveTimer?.cancel()
        saveTimer = nil
        highlighter.cancel()
        host = nil
    }

    // MARK: The view's edits

    /// The person changed the view's text by `op` (against `text`). `typing`: one typed character or deletion (joins the
    /// last undo step when it continues it). False: the session refused it; the view must put `text` back.
    @discardableResult
    public func edit(_ op: TextOp, typing: Bool) -> Bool {
        let coalescing = typing && EditorTyping.coalesces(op, after: lastEdit)
        guard session.edit([op], coalescing: coalescing, from: observer) else { return false }
        applyToMirror(op)
        lastEdit = typing ? op : nil
        selection = EditorSelection(location: op.offset + op.text.utf16.count)
        report()
        noteEdit()
        host?.highlightsChanged()
        return true
    }

    /// The person replaced several ranges at once (the find bar's Replace All, #1171): `ops` in order, each against the
    /// text the ones before it left (`EditorReplaceAll`). One edit: one op batch to the daemon, one undo step; the caret
    /// goes after the last replacement. False: the session refused it, nothing changed.
    @discardableResult
    public func edit(_ ops: [TextOp]) -> Bool {
        guard let last = ops.last else { return true }
        guard session.edit(ops, coalescing: false, from: observer) else { return false }
        for op in ops { applyToMirror(op) }
        lastEdit = nil
        selection = EditorSelection(location: last.offset + last.text.utf16.count)
        report()
        noteEdit()
        host?.highlightsChanged()
        return true
    }

    /// The view's selection moved. `byPerson`: a click or arrow key (not the caret following an edit) ends the undo step.
    public func select(_ selection: EditorSelection, byPerson: Bool) {
        let clamped = Self.clamped(selection, length: text.length)
        // After an edit `selection` is the caret it left: the view reporting that same caret continues the step.
        if byPerson, clamped != self.selection {
            session.breakUndoCoalescing()
            lastEdit = nil
        }
        self.selection = clamped
        report()
    }

    /// The view gained focus: its selection is the person's current one again (#1174).
    public func focused() { report(force: true) }

    /// Tells the session where the caret is (agents read it, #1174), unless it already has it.
    private func report(force: Bool = false) {
        guard force || reportedSelection != selection else { return }
        reportedSelection = selection
        session.reportSelection(selection)
    }

    /// An agent's `layout.reveal` range (#1174): selected, its first line the top shown (clamped to the text), at once
    /// when the text is here (open, or kept while reconnecting), else once it has loaded (winning over a restored place).
    /// A file the editor can't hold drops it. Ends the undo step like a click.
    public func reveal(_ range: EditorLineRange) {
        switch session.phase {
        case .open, .reconnecting: applyReveal(range)
        case .loading: pendingReveal = range
        case .previewOnly, .unsupported, .failed: pendingReveal = nil
        }
    }

    private func applyReveal(_ range: EditorLineRange) {
        pendingReveal = nil
        pendingPlace = nil
        let resolved = range.resolved(in: text as String)
        session.breakUndoCoalescing()
        lastEdit = nil
        selection = Self.clamped(EditorSelection(location: resolved.location, length: resolved.length), length: text.length)
        topLocation = lineStart(selection.location)
        report()
        host?.select(selection)
        host?.scroll(toTop: topLocation)
    }

    /// Go to line (#1171): the caret at `request` (clamped), which the view selects and scrolls to. Ends the undo step
    /// like a click.
    public func goTo(_ request: EditorGoToLine.Request) {
        let target = EditorGoToLine.target(request, lines: lines, text: text)
        session.breakUndoCoalescing()
        lastEdit = nil
        selection = EditorSelection(location: target.location)
        report()
        host?.select(selection)
    }

    public func undo() { step(session.undo()) }
    public func redo() { step(session.redo()) }

    private func step(_ landed: EditorSelection?) {
        lastEdit = nil
        guard let landed else { return }
        selection = Self.clamped(landed, length: text.length)
        report()
        noteEdit()
        host?.select(selection)
    }

    // MARK: Place (#1222)

    /// Where the view is (the tab keeps it while off screen).
    public var place: EditorViewPlace { EditorViewPlace(selection: selection, topLocation: topLocation) }

    /// The view scrolled: `location` (UTF-16) is the first text shown.
    public func scrolled(toTop location: Int) {
        guard pendingPlace == nil else { return }
        topLocation = lineStart(location)
    }

    /// Put the view back at `place` (the tab shown again): at once when the text is here, else once it has loaded.
    /// Clamped to the text then (the file may have changed meanwhile).
    public func restore(_ place: EditorViewPlace) {
        guard session.phase == .open else {
            pendingPlace = place
            return
        }
        apply(place)
        // Read first: selecting scrolls the caret into view, and that scroll reports a top of its own.
        let top = topLocation
        host?.select(selection)
        host?.scroll(toTop: top)
    }

    private func apply(_ place: EditorViewPlace) {
        pendingPlace = nil
        selection = Self.clamped(place.selection, length: text.length)
        topLocation = lineStart(place.topLocation)
    }

    /// The start of the line holding `location` (clamped to the text).
    private func lineStart(_ location: Int) -> Int {
        lines.start(ofLine: lines.line(at: max(0, min(location, text.length))))
    }

    // MARK: Session changes

    private func received(_ change: EditorTextChange) {
        let mapped = change.origin == .loaded ? EditorSelection(location: 0) : selection.mapped(through: change.ops)
        // The session carries its copy of the report the same way.
        reportedSelection = change.origin == .loaded ? nil : reportedSelection?.mapped(through: change.ops)
        for op in change.ops { applyToMirror(op) }
        selection = Self.clamped(mapped, length: text.length)
        let restoring = change.origin == .loaded ? pendingPlace : nil
        if let restoring { apply(restoring) }
        let top = topLocation
        if change.origin == .loaded || change.origin == .rebased { lastEdit = nil }
        foreignChanges += 1
        host?.apply(change.ops, selection: selection)
        if restoring != nil { host?.scroll(toTop: top) }
        if change.origin == .loaded, let pendingReveal { applyReveal(pendingReveal) }
        if change.origin == .loaded { loadHighlighting() } else { host?.highlightsChanged() }
    }

    private func applyToMirror(_ op: TextOp) {
        let before = lines
        text.replaceCharacters(in: NSRange(location: op.offset, length: op.length), with: op.text)
        lines.apply(op) { [text] range in
            var buffer = [unichar](repeating: 0, count: range.count)
            text.getCharacters(&buffer, range: NSRange(location: range.lowerBound, length: range.count))
            return buffer
        }
        highlighter.apply(op, before: before, after: lines, text: text)
    }

    // MARK: Highlighting

    /// Colours for the lines of `visible` (UTF-16) not painted yet.
    public func restyle(visible: Range<Int>) -> [EditorHighlighter.Restyle] {
        let clamped = max(0, min(visible.lowerBound, text.length)) ..< max(0, min(visible.upperBound, text.length))
        return highlighter.restyle(visible: clamped, lines: lines, text: text)
    }

    /// The language pop-up's pick (#1172; canonical, nil = Plain Text): a new tree in `language`, every colour shown dropped.
    /// The same language again does nothing.
    public func setLanguage(_ language: String?) {
        let canonical = Languages.canonical(language)
        guard canonical != self.language else { return }
        highlighter.cancel()
        highlighter = EditorHighlighter(language: canonical)
        self.language = canonical
        host?.highlightsReset()
        loadHighlighting()
    }

    /// Every line is painted again on the next `restyle` (the view's text was replaced whole and lost its colours).
    public func invalidateHighlights() { highlighter.invalidate() }

    private func loadHighlighting() {
        guard highlighter.highlights, text.length > 0 else { return }
        highlighter.load({ [weak self] in (self?.text as String?) ?? "" }, ready: { [weak self] in self?.host?.highlightsChanged() })
    }

    // MARK: Save state

    /// What Share sends for this file (#479): once edited here, the text as shown (UTF-8, the file's BOM kept; an autosave
    /// may not have reached the disk yet); nil: untouched here or not open, read the file from its host.
    public var sharedBytes: Data? {
        guard editedHere, session.phase == .open else { return nil }
        return (session.hasBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data((text as String).utf8)
    }

    private func noteEdit() {
        editedHere = true
        savePending = true
        saveTimer?.cancel()
        saveTimer = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.saveSettle) } catch { return }
            self?.savePending = false
        }
    }

    /// The strip's text for this view.
    public var strip: EditorPresentation.Strip {
        EditorPresentation.strip(
            editor: EditorPresentation.Editor(session, editedHere: editedHere), savePending: savePending, selection: selection,
            lines: lines, bom: session.hasBOM, fallback: session.lineEnding
        )
    }

    private static func clamped(_ selection: EditorSelection, length: Int) -> EditorSelection {
        let location = max(0, min(selection.location, length))
        return EditorSelection(location: location, length: max(0, min(selection.length, length - location)))
    }
}
