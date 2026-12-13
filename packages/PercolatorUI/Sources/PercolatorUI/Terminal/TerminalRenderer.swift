import Foundation
import Observation
import PercolatorClient

/// A terminal view the session and its host drive (#336): bytes in through `TerminalOutputSink`, keystrokes and size
/// back out, and everything a host sets (font, theme, focus, links). No AppKit/UIKit types: the Mac host (an `NSView`
/// renderer) and the iOS one (a `UIView` renderer) drive the same surface. Engine code stays in the engine's files
/// (`SwiftTerm*.swift`).
@MainActor
public protocol TerminalRenderer: TerminalOutputSink {
    var onInput: ((Data) -> Void)? { get set }
    var onResize: ((_ cols: Int, _ rows: Int) -> Void)? { get set }
    /// What's on screen changed: output drawn, scrolled or resized (the link bubble looks again, `TerminalLinkHover`).
    var onScreenChange: (() -> Void)? { get set }
    /// Takes focus when the view is added to a window (set before it is: read once there).
    var wantsFocus: Bool { get set }
    /// The view gained focus, however that came about (restore, click, ⌘T).
    var onFocusGained: (() -> Void)? { get set }
    /// A clicked web link (`TerminalLinks` rules); unset: the system opener.
    var onOpenLink: ((URL, _ commandDown: Bool) -> Void)? { get set }
    /// The grid's size now (0×0 before the view has one).
    var gridSize: (cols: Int, rows: Int) { get }
    /// The terminal font setting (`TerminalFontSetting` normalizes it). Free when unchanged; a change never resets what
    /// runs in the terminal (modes, scroll region, colours).
    func apply(fontFamily: String?, size: Double)
    /// Default colours and light/dark preference. Free when unchanged; a change keeps modes and is reported to programs
    /// (OSC 10/11 answers, a `CSI ? 2031` subscriber's update).
    func apply(theme: TerminalTheme)
    /// The web link at `point` (top-left origin in the view's bounds) as `LinkDestination` shows it; nil off a link.
    func linkDestination(at point: CGPoint) -> String?
    /// The selected text, nil without a selection.
    var selectedText: String? { get }
    func clearSelection()
    /// What the screen shows once everything fed so far is parsed (see `drained()`).
    func screen() -> TerminalScreenState
    /// Returns once everything fed so far is parsed.
    func drained() async
}

/// Which links a terminal may open: web links only (a program in the terminal must not launch arbitrary URL schemes).
public enum TerminalLinks {
    public static func url(from link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}

/// The link under the pointer over a terminal (#535): its destination (`LinkDestination`), shown in a bubble. It appears
/// once the pointer rests (`rest`: a pointer crossing the terminal takes no terminal lock), follows the pointer at once
/// while shown, and is looked up again when the screen changes under it (`contentChanged`). `lookup` asks the renderer
/// (point = top-left origin in its bounds); none = nothing shows.
@MainActor @Observable public final class TerminalLinkHover {
    public static let rest: Duration = .milliseconds(150)
    public private(set) var destination: String?
    @ObservationIgnored public var lookup: (@MainActor (CGPoint) -> String?)?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var point: CGPoint?
    @ObservationIgnored private var resting: Task<Void, Never>?

    /// Waiting for the pointer to rest (a test seam).
    var isResting: Bool { resting != nil }

    public init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    public func moved(to point: CGPoint) {
        self.point = point
        if destination != nil {
            update()
            return
        }
        resting?.cancel()
        resting = Task { [clock] in
            do { try await clock.sleep(for: Self.rest) } catch { return }
            self.resting = nil
            self.update()
        }
    }

    public func ended() {
        point = nil
        resting?.cancel()
        resting = nil
        show(nil)
    }

    /// New output, a scroll or a resize: the link under a resting pointer may be another one now.
    public func contentChanged() {
        guard point != nil, resting == nil else { return }
        update()
    }

    private func update() {
        show(point.flatMap { lookup?($0) })
    }

    private func show(_ found: String?) {
        if found != destination { destination = found }
    }
}

/// Passes on a renderer's size changes: not empty ones, not the same size twice.
public struct TerminalSizeFilter: Sendable {
    private var last: (cols: Int, rows: Int)?

    public init() {}

    public mutating func shouldSend(cols: Int, rows: Int) -> Bool {
        guard cols > 0, rows > 0, last?.cols != cols || last?.rows != rows else { return false }
        last = (cols, rows)
        return true
    }
}

/// Rate-limits the terminal bell, so a program printing BEL in a loop beeps once per interval rather than nonstop.
public struct TerminalBell: Sendable {
    public let minimumInterval: Duration
    private var lastRing: ContinuousClock.Instant?

    public init(minimumInterval: Duration = .milliseconds(500)) {
        self.minimumInterval = minimumInterval
    }

    public mutating func shouldRing(at now: ContinuousClock.Instant = .now) -> Bool {
        if let lastRing, now - lastRing < minimumInterval { return false }
        lastRing = now
        return true
    }
}
