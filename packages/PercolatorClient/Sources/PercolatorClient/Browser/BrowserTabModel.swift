import Foundation
import Observation
import os
import PercolatorProtocol

/// Which daemon tab a `BrowserTabModel` drives: the tab and the session holding it (topic, mirror entry).
public struct BrowserTabKey: Hashable, Sendable {
    public let session: SessionID
    public let tab: BrowserTabID

    public init(session: SessionID, tab: BrowserTabID) {
        self.session = session
        self.tab = tab
    }
}

/// What a `BrowserTabModel` asks of its daemon (`DaemonStore`; a fake in tests).
@MainActor
public protocol BrowserTabSource: AnyObject {
    func session(_ id: SessionID) -> Session?
    func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport
    func sendBrowserInput(_ params: BrowserInputParams) async throws
    func browserViewerEvents(for tab: BrowserTabID) -> AsyncStream<BrowserViewerKind>
}

extension DaemonStore: BrowserTabSource {}

/// One daemon browser tab as a local viewer drives it (#323), shared per tab (`BrowserTabModelRegistry`). Holds the
/// session's topic from start to stop (input and geometry are high-frequency: no per-call sub/unsub). Geometry: one
/// request in flight, newest wins, an equal one skipped, a refused one not retried until a newer one (or a context
/// change). Input: FIFO, one in flight, moves/drags and scroll changes coalesced while queued, dropped while the tab
/// has no page context (nothing shown to act on) or the queue is full. Focus: deduped, re-sent with each new context.
@MainActor @Observable
public final class BrowserTabModel {
    public static let maxQueuedInputs = 256
    /// Hard cap on queued inputs: edges, keys, text and focus are taken past `maxQueuedInputs` (only motion is shed there).
    public static let hardQueuedInputs = 4 * maxQueuedInputs
    private static let log = Logger(subsystem: "com.butitworks.percolator", category: "browser-tab")

    public let key: BrowserTabKey
    /// The page's cursor (`cef_cursor_type_t`; 0 = pointer).
    public private(set) var cursor = 0
    /// Caret, selection and composition, for the viewer's text input system.
    public private(set) var caret: BrowserCaret?
    /// The daemon refused the last geometry (`browserUnavailable`: no host, fused; `notFound`: tab gone).
    public private(set) var failure: ProtocolError?
    /// A page context was shown at some point (a later nil = the page went away: crash, host lost).
    public private(set) var hadContext = false
    /// A ⌘-key the page didn't use; the view gives it to the app's menus.
    @ObservationIgnored public var onKeyUnhandled: (@MainActor (BrowserHostKeyUnhandled) -> Void)?

    @ObservationIgnored private let source: any BrowserTabSource
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var contextWatch: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var lastContext: UInt32?
    @ObservationIgnored private var wantedGeometry: BrowserGeometryParams?
    @ObservationIgnored private var appliedGeometry: BrowserGeometryParams?
    @ObservationIgnored private var geometryTask: Task<Void, Never>?
    /// Bumped by each context change: an answer to a request sent under an older one doesn't count as applied.
    @ObservationIgnored private var geometryEpoch = 0
    @ObservationIgnored private var queue: [BrowserHostInput] = []
    @ObservationIgnored private var inputTask: Task<Void, Never>?
    @ObservationIgnored private var wantedFocus: Bool?
    @ObservationIgnored private var sentFocus: Bool?
    @ObservationIgnored private var open = OpenInputs()
    /// Test seams: requests sent.
    @ObservationIgnored private(set) var geometrySends = 0
    @ObservationIgnored private(set) var inputSends = 0
    @ObservationIgnored private(set) var contextChanges = 0

    public init(key: BrowserTabKey, source: any BrowserTabSource, topic: SessionTopic? = nil) {
        self.key = key
        self.source = source
        hold = TopicHold(topic)
    }

    /// The tab as the mirror has it now (observed through the source).
    public var tab: BrowserTab? { source.session(key.session)?.browserTabs?.first { $0.id == key.tab } }
    /// The host's `CALayerHost` context (local connections only); nil until the host shows the page, after a crash.
    public var contextID: UInt32? { tab?.contextID }

    isolated deinit {
        events?.cancel()
        contextWatch?.cancel()
        geometryTask?.cancel()
        inputTask?.cancel()
    }

    // MARK: Lifecycle

    public func start(after previous: Task<Void, Never>? = nil) {
        guard !started, !stopped else { return }
        started = true
        // The context shown now is the baseline: the first observation of it isn't a change (no duplicate focus/geometry).
        lastContext = contextID
        hadContext = lastContext != nil
        let viewer = source.browserViewerEvents(for: key.tab)
        events = Task { [weak self] in
            await previous?.value
            guard let hold = self?.hold, self?.stopped == false else { return }
            await hold.join()
            for await kind in viewer {
                guard let self, !self.stopped else { return }
                self.receive(kind)
            }
        }
        let contexts = Observations { @MainActor [weak self] in self?.contextID }
        contextWatch = Task { [weak self] in
            for await context in contexts {
                guard let self, !self.stopped else { return }
                self.contextChanged(to: context)
            }
        }
    }

    /// Stops reading viewer events and sending; leaves the topic once the join (if any) is done. Queued input is dropped,
    /// but while a page is shown the host is told what this viewer leaves open: a closing edge for every button, key or
    /// scroll gesture it was sent the start of, and `focus(false)` when the page was last sent focus. Best effort, after
    /// the input in flight, bounded by `farewellLimit` (a hung request never holds up teardown).
    public func stop() async {
        guard !stopped else { return }
        stopped = true
        events?.cancel()
        contextWatch?.cancel()
        geometryTask?.cancel()
        queue = []
        var farewell = contextID != nil ? open.closingEdges() : []
        if contextID != nil, sentFocus == true { farewell.append(.focus(false)) }
        open = OpenInputs()
        sentFocus = nil
        await sendFarewell(farewell, after: inputTask)
        inputTask?.cancel()
        await events?.value
        await contextWatch?.value
        await hold.leave()
    }

    /// How long `stop` waits for the in-flight input and its closing inputs.
    @ObservationIgnored var farewellLimit: Duration = .seconds(1)

    private func sendFarewell(_ inputs: [BrowserHostInput], after inFlight: Task<Void, Never>?) async {
        guard !inputs.isEmpty else { return }
        let source = source, tab = key.tab
        let (done, finished) = AsyncStream.makeStream(of: Void.self)
        let sender = Task {
            await inFlight?.value
            for input in inputs {
                guard !Task.isCancelled else { break }
                do {
                    try await source.sendBrowserInput(BrowserInputParams(tabID: tab, args: input.args()))
                } catch {
                    Self.log.debug("browser closing input refused: \(String(describing: error), privacy: .public)")
                }
            }
            finished.finish()
        }
        let limit = farewellLimit
        let timer = Task {
            try? await Task.sleep(for: limit)
            finished.finish()
        }
        for await _ in done {}
        timer.cancel()
        sender.cancel()
    }

    /// Test seam: waits until no geometry or input request is in flight.
    func settle() async {
        while let task = geometryTask ?? inputTask { await task.value }
    }

    // MARK: Viewer events

    private func receive(_ kind: BrowserViewerKind) {
        switch kind {
        case .cursor(let type): cursor = type
        case .caret(let value): caret = value
        case .keyUnhandled(let key): onKeyUnhandled?(key)
        }
    }

    private func contextChanged(to context: UInt32?) {
        let previous = lastContext
        lastContext = context
        guard context != previous else { return }
        contextChanges += 1
        let hadBefore = hadContext
        if context == nil {
            caret = nil
            cursor = 0
        } else {
            hadContext = true
        }
        // Queued input targets the old page. A button, key or scroll gesture the host already got the start of is
        // closed (the host keeps no per-page state of its own: tab.mm tracks no pressed buttons/keys).
        // A context lost (nil) means the host or its renderer is gone with that state: nothing to close.
        queue = context == nil ? [] : open.closingEdges()
        open = OpenInputs()
        pumpInput()
        if previous != nil || hadBefore || failure != nil {
            // Reload, renderer crash or a lost/relaunched host (also: an earlier resend was refused): put the tab window
            // behind the pane again (a request also relaunches a crashed host; its replay restores the size only).
            geometryEpoch += 1
            appliedGeometry = nil
            pumpGeometry()
        }
        sentFocus = nil
        flushFocus()
    }

    // MARK: Geometry

    public func setGeometry(_ params: BrowserGeometryParams) {
        guard !stopped, params.tabID == key.tab, params != wantedGeometry else { return }
        wantedGeometry = params
        pumpGeometry()
    }

    private func pumpGeometry() {
        guard !stopped, geometryTask == nil, let wanted = wantedGeometry, wanted != appliedGeometry else { return }
        geometrySends += 1
        let source = source
        let epoch = geometryEpoch
        geometryTask = Task { [weak self] in
            var refusal: (any Error)?
            do { _ = try await source.setBrowserGeometry(wanted) } catch { refusal = error }
            self?.geometryAnswered(wanted, epoch: epoch, refusal: refusal)
        }
    }

    private func geometryAnswered(_ sent: BrowserGeometryParams, epoch: Int, refusal: (any Error)?) {
        geometryTask = nil
        guard !stopped else { return }
        // Refused or not, it isn't sent again: the same size would fail the same way (a newer one or a context change
        // does). An answer to a request from before a context change leaves it unapplied: the new page needs its own.
        if epoch == geometryEpoch { appliedGeometry = sent }
        if let refusal {
            if epoch == geometryEpoch, let error = refusal as? ProtocolError { failure = error }
            Self.log.debug("browser geometry failed: \(String(describing: refusal), privacy: .public)")
        } else if epoch == geometryEpoch {
            failure = nil
        }
        pumpGeometry()
    }

    // MARK: Input

    public func send(_ input: BrowserHostInput) {
        guard !stopped, contextID != nil else { return }
        if case .focus(let on) = input {
            setFocus(on)
            return
        }
        enqueue(input)
    }

    public func setFocus(_ on: Bool) {
        guard !stopped else { return }
        wantedFocus = on
        flushFocus()
    }

    private func flushFocus() {
        guard !stopped, let wantedFocus, wantedFocus != sentFocus, contextID != nil else { return }
        // The queue is empty of focus here or holds an older value (sentFocus is what was last queued/sent).
        sentFocus = wantedFocus
        enqueue(.focus(wantedFocus))
    }

    /// A full queue (`maxQueuedInputs`) sheds motion (the oldest queued move/drag/scroll change, else the new motion);
    /// button/key/scroll edges, text and focus are taken up to `hardQueuedInputs` (a dropped `up` leaves a button stuck),
    /// beyond it the oldest entries that are not edges go, then the oldest of any kind except the latest focus.
    private func enqueue(_ input: BrowserHostInput) {
        if Self.coalesce(input, into: &queue) {
            pumpInput()
            return
        }
        if queue.count >= Self.maxQueuedInputs {
            if let oldest = queue.firstIndex(where: Self.isMotion) {
                queue.remove(at: oldest)
            } else if Self.isMotion(input) {
                Self.log.error("browser input queue full: motion dropped")
                return
            }
        }
        if queue.count >= Self.hardQueuedInputs {
            Self.log.error("browser input queue over its hard cap: dropping the oldest")
            if let oldest = queue.firstIndex(where: { !Self.isEdge($0) && !$0.isFocus }) {
                queue.remove(at: oldest)
            } else {
                let latestFocus = queue.lastIndex(where: \.isFocus)
                if let oldest = queue.indices.first(where: { $0 != latestFocus }) { queue.remove(at: oldest) }
            }
        }
        queue.append(input)
        pumpInput()
    }

    private static func isEdge(_ input: BrowserHostInput) -> Bool {
        switch input {
        case .mouse(let m): m.phase == .down || m.phase == .up
        case .scroll(let s): s.phase == .begin || s.phase == .end || s.phase == .cancel || s.momentum == .begin || s.momentum == .end
        case .key(let k): !k.isRepeat
        default: false
        }
    }

    private static func isMotion(_ input: BrowserHostInput) -> Bool {
        switch input {
        case .mouse(let m): m.phase == .move || m.phase == .drag
        case .scroll(let s): s.phase == .change || (s.phase == .none && s.momentum == .change)
        default: false
        }
    }

    /// Merges `input` into the queue's last entry when both are the same pointer motion (move/drag: newest position) or
    /// the same scroll change (deltas summed, newest position); true when merged.
    static func coalesce(_ input: BrowserHostInput, into queue: inout [BrowserHostInput]) -> Bool {
        guard let last = queue.last else { return false }
        switch (last, input) {
        case let (.mouse(old), .mouse(new))
            where (new.phase == .move || new.phase == .drag) && old.phase == new.phase && old.button == new.button && old.mods == new.mods:
            queue[queue.count - 1] = input
            return true
        case let (.scroll(old), .scroll(new))
            where (new.phase == .change || (new.phase == .none && new.momentum == .change))
            && old.phase == new.phase && old.momentum == new.momentum && old.precise == new.precise && old.mods == new.mods:
            guard let merged = try? BrowserHostInput.Scroll(x: new.x, y: new.y, dx: old.dx + new.dx, dy: old.dy + new.dy,
                                                             precise: new.precise, momentum: new.momentum, phase: new.phase, mods: new.mods)
            else { return false }
            queue[queue.count - 1] = .scroll(merged)
            return true
        default:
            return false
        }
    }

    private func pumpInput() {
        guard !stopped, inputTask == nil, !queue.isEmpty else { return }
        let input = queue.removeFirst()
        open.sent(input)
        inputSends += 1
        let params = BrowserInputParams(tabID: key.tab, args: input.args())
        let source = source
        inputTask = Task { [weak self] in
            do {
                try await source.sendBrowserInput(params)
            } catch {
                Self.log.debug("browser input refused: \(String(describing: error), privacy: .public)")
            }
            self?.inputAnswered()
        }
    }

    private func inputAnswered() {
        inputTask = nil
        pumpInput()
    }
}

/// Mouse buttons, keys and scroll gestures the host has been sent the start of and not the end: closed when the page
/// changes under them (their queued ends are dropped with the rest of the old page's input).
private struct OpenInputs {
    private var buttons: [BrowserHostInput.MouseButton: BrowserHostInput.Mouse] = [:]
    private var keys: [UInt16: BrowserHostInput.Key] = [:]
    private var scroll: BrowserHostInput.Scroll?

    mutating func sent(_ input: BrowserHostInput) {
        switch input {
        case .mouse(let m):
            switch m.phase {
            case .down, .drag: buttons[m.button] = m
            case .up: buttons[m.button] = nil
            case .move: break
            }
        case .key(let k):
            keys[k.code] = k.down ? k : nil
        case .scroll(let s):
            let running = s.phase == .begin || s.phase == .change || s.momentum == .begin || s.momentum == .change
            scroll = running ? s : nil
        default:
            break
        }
    }

    func closingEdges() -> [BrowserHostInput] {
        var edges: [BrowserHostInput] = []
        for m in buttons.values {
            if let up = try? BrowserHostInput.Mouse(phase: .up, button: m.button, x: m.x, y: m.y, mods: m.mods) {
                edges.append(.mouse(up))
            }
        }
        for k in keys.values {
            if let up = try? BrowserHostInput.Key(down: false, code: k.code, mods: k.mods) { edges.append(.key(up)) }
        }
        if let s = scroll {
            let phaseOpen = s.phase == .begin || s.phase == .change
            if let end = try? BrowserHostInput.Scroll(x: s.x, y: s.y, precise: s.precise, momentum: phaseOpen ? .none : .end,
                                                       phase: phaseOpen ? .end : .none, mods: s.mods) {
                edges.append(.scroll(end))
            }
        }
        return edges
    }
}
