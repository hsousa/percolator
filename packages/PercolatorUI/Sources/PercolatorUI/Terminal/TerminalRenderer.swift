import Foundation
import Observation
import PercolatorClient

/// A terminal view the session can drive: bytes in through `TerminalOutputSink`, keystrokes and size back out.
@MainActor
public protocol TerminalRenderer: TerminalOutputSink {
    var onInput: ((Data) -> Void)? { get set }
    var onResize: ((_ cols: Int, _ rows: Int) -> Void)? { get set }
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
