import Foundation
import Observation
import os
import PercolatorProtocol

/// Which daemon tab a `BrowserTabModel` drives: the tab, the session holding it (topic, mirror entry) and the surface
/// shown (#417: the page, or the tab's DevTools inspector; one model per surface).
public struct BrowserTabKey: Hashable, Sendable {
    public let session: SessionID
    public let tab: BrowserTabID
    public let surface: BrowserSurface

    public init(session: SessionID, tab: BrowserTabID, surface: BrowserSurface = .page) {
        self.session = session
        self.tab = tab
        self.surface = surface
    }

    /// The surface as requests name it: nil for the page (its requests stay as before #416).
    public var wireSurface: BrowserSurface? { surface == .page ? nil : surface }
}

/// A native request of the page waiting for this viewer (#344).
public enum BrowserNativeUI: Hashable, Sendable {
    case menu(BrowserMenu)
    case fileChooser(BrowserFileChooser)
    case permission(BrowserPermission)

    public var id: Int {
        switch self {
        case .menu(let menu): menu.id
        case .fileChooser(let chooser): chooser.id
        case .permission(let permission): permission.id
        }
    }

    /// The answer that refuses it when nobody chose (busy, replaced, no window): `dismiss` (menu/chooser cancelled,
    /// permission dismissed: the page may ask again). Never `allow(false)`: that DENY sticks to the origin.
    public var refusal: BrowserNativeAnswer { .dismiss }
}

/// What a `BrowserTabModel` asks of its daemon (`DaemonStore`; a fake in tests).
@MainActor
public protocol BrowserTabSource: AnyObject {
    func session(_ id: SessionID) -> Session?
    func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport
    func sendBrowserInput(_ params: BrowserInputParams) async throws
    func browserViewerEvents(for tab: BrowserTabID, surface: BrowserSurface) -> AsyncStream<BrowserViewerKind>
    /// +1 per daemon link: the daemon forgot this connection's viewing (#344).
    var linkGeneration: Int { get }
    func setBrowserViewer(_ tab: BrowserTabID, attached: Bool, surface: BrowserSurface?) async throws
    func answerBrowserNative(_ params: BrowserNativeAnswerParams) async throws
}

extension DaemonStore: BrowserTabSource {}

/// One daemon browser tab as a local viewer drives it (#323), shared per tab (`BrowserTabModelRegistry`). Holds the
/// session's topic from start to stop (input and geometry are high-frequency: no per-call sub/unsub). Geometry: one
/// request in flight, newest wins, an equal one skipped, a refused one not retried until a newer one (or a context
/// change). Input: FIFO, one in flight, moves/drags and scroll changes coalesced while queued, dropped while the tab
/// has no page context (nothing shown to act on) or the queue is full. Focus: deduped, re-sent with each new context. Native UI (#344): attached as the tab's viewer from start (after the topic join) to stop (detach bounded by `farewellLimit`) and again on each new link; the page's requests arrive one at a time in `pendingNativeUI` (a menu replaces a pending request, which is refused; another kind while one is pending is refused at once), answered with `answer(_:with:)`, dropped without an answer on `nativeCancelled`, a lost page or a new link.
@MainActor @Observable
public final class BrowserTabModel {
    public static let maxQueuedInputs = 256
    /// Hard cap on queued inputs: edges, keys, text and focus are taken past `maxQueuedInputs` (only motion is shed there).
    public static let hardQueuedInputs = 4 * maxQueuedInputs
    private static let log = Logger(subsystem: "dev.percolator.client", category: "browser-tab")

    public let key: BrowserTabKey
    /// The page's cursor (`cef_cursor_type_t`; 0 = pointer).
    public private(set) var cursor = 0
    /// Caret, selection and composition, for the viewer's text input system.
    public private(set) var caret: BrowserCaret?
    /// The link URL to show in the status bar; nil = none.
    public private(set) var statusURL: String?
    /// The two-finger back/forward swipe under way over the page; nil = none.
    public private(set) var swipe: BrowserSwipe?
    /// The daemon refused the last geometry (`browserUnavailable`: no host, fused; `notFound`: tab gone).
    public private(set) var failure: ProtocolError?
    /// A page context was shown at some point (a later nil = the page went away: crash, host lost).
    public private(set) var hadContext = false
    /// A ⌘-key the page didn't use; the view gives it to the app's menus.
    @ObservationIgnored public var onKeyUnhandled: (@MainActor (BrowserHostKeyUnhandled) -> Void)?
    /// The page's native request waiting for this viewer (#344); nil once answered, refused or cancelled.
    public private(set) var pendingNativeUI: BrowserNativeUI?
    /// The surface presenting `pendingNativeUI` (claimed with the key refeed: of two windows on one tab, the focused one).
    @ObservationIgnored public var nativeOwner: ObjectIdentifier?

    @ObservationIgnored private let source: any BrowserTabSource
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var contextWatch: Task<Void, Never>?
    @ObservationIgnored private var linkWatch: Task<Void, Never>?
    /// The first attach and the re-attach after a new link: tracked and cancelled by `stop`, never awaited unbounded.
    @ObservationIgnored private var attachTask: Task<Void, Never>?
    @ObservationIgnored private var reattachTask: Task<Void, Never>?
    /// A link change since the re-attach in flight started: it sends once more (bumps coalesce, one in flight).
    @ObservationIgnored private var reattachWanted = false
    /// The link generation the latest attach was sent on: a link change already covered by it re-attaches nothing.
    @ObservationIgnored private var attachedGeneration: Int?
    /// The attach was sent (or is on its way): stop detaches, a new link re-attaches.
    @ObservationIgnored private var attached = false
    /// Test seam: viewer states sent.
    @ObservationIgnored private(set) var viewerSends: [Bool] = []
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
    /// The host's `CALayerHost` context (local connections only); nil until the host shows the page, after a crash. The
    /// inspector surface's (#417): the open inspector's, nil while closed or before the host reported one.
    public var contextID: UInt32? {
        switch key.surface {
        case .page: tab?.contextID
        case .inspector: tab?.inspector?.contextID
        }
    }

    isolated deinit {
        events?.cancel()
        contextWatch?.cancel()
        linkWatch?.cancel()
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
        let viewer = source.browserViewerEvents(for: key.tab, surface: key.surface)
        events = Task { [weak self] in
            await previous?.value
            guard let hold = self?.hold, self?.stopped == false else { return }
            await hold.join()
            self?.beginAttach()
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
        let source = source
        let links = Observations { @MainActor in source.linkGeneration }
        // The generation at start is the baseline, read here (not at the watcher's first turn: a bump before it must count).
        var seen = source.linkGeneration
        linkWatch = Task { [weak self] in
            for await generation in links {
                guard let self, !self.stopped else { return }
                guard generation != seen else { continue }
                seen = generation
                self.linkChanged()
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
        linkWatch?.cancel()
        attachTask?.cancel()
        reattachTask?.cancel()
        reattachWanted = false
        pendingNativeUI = nil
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
        await linkWatch?.value
        if attached {
            attached = false
            // Not behind an attach still in flight (it may hang): requests on one link are answered in order.
            await bounded { [weak self] in await self?.sendViewer(false) }
        }
        await hold.leave()
    }

    /// How long `stop` waits for the in-flight input and its closing inputs.
    @ObservationIgnored var farewellLimit: Duration = .seconds(1)

    private func sendFarewell(_ inputs: [BrowserHostInput], after inFlight: Task<Void, Never>?) async {
        guard !inputs.isEmpty else { return }
        let source = source, tab = key.tab, surface = key.wireSurface
        await bounded {
            await inFlight?.value
            for input in inputs {
                guard !Task.isCancelled else { break }
                do {
                    try await source.sendBrowserInput(BrowserInputParams(tabID: tab, args: input.args(), surface: surface))
                } catch {
                    Self.log.debug("browser closing input refused: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// Runs `work`, waiting at most `farewellLimit` (a hung request never holds up teardown); then cancels it.
    private func bounded(_ work: @escaping @MainActor () async -> Void) async {
        let (done, finished) = AsyncStream.makeStream(of: Void.self)
        let worker = Task {
            await work()
            finished.finish()
        }
        let limit = farewellLimit
        let timer = Task {
            try? await Task.sleep(for: limit)
            finished.finish()
        }
        for await _ in done {}
        timer.cancel()
        worker.cancel()
    }

    // MARK: Native UI (#344)

    private func beginAttach() {
        guard !stopped, attachTask == nil else { return }
        attached = true
        attachedGeneration = source.linkGeneration
        attachTask = Task { [weak self] in await self?.sendViewer(true) }
    }

    private func sendViewer(_ on: Bool) async {
        if on {
            if stopped || Task.isCancelled { return }
            attachedGeneration = source.linkGeneration
        }
        viewerSends.append(on)
        do {
            try await source.setBrowserViewer(key.tab, attached: on, surface: key.wireSurface)
        } catch {
            Self.log.debug("browser viewer \(on ? "attach" : "detach", privacy: .public) refused: \(String(describing: error), privacy: .public)")
        }
    }

    /// A new daemon link: it dropped this connection's viewing and every open request with it.
    private func linkChanged() {
        pendingNativeUI = nil
        statusURL = nil
        swipe = nil
        guard attached else { return } // the first attach is still on its way
        if reattachTask == nil, attachedGeneration == source.linkGeneration { return }
        reattachWanted = true
        guard reattachTask == nil else { return }
        reattachTask = Task { [weak self] in
            while let self, self.reattachWanted, !self.stopped, !Task.isCancelled {
                self.reattachWanted = false
                guard self.attachedGeneration != self.source.linkGeneration else { continue }
                await self.sendViewer(true)
            }
            self?.reattachTask = nil
        }
    }

    /// One request at a time: a menu replaces whatever is pending (refused); another kind while one is pending is refused.
    /// The inspector surface has no native UI (the daemon sends none for it): a stray one is never shown.
    private func present(_ request: BrowserNativeUI) {
        guard key.surface == .page else { return }
        if let current = pendingNativeUI {
            guard case .menu = request else { return reply(request, request.refusal) }
            reply(current, current.refusal)
        }
        pendingNativeUI = request
    }

    /// Answers the pending request `id` and clears it; any other id (stale UI, answered already) does nothing.
    public func answer(_ id: Int, with answer: BrowserNativeAnswer) {
        guard let current = pendingNativeUI, current.id == id else { return }
        pendingNativeUI = nil
        reply(current, answer)
    }

    private func reply(_ request: BrowserNativeUI, _ answer: BrowserNativeAnswer) {
        let params = BrowserNativeAnswerParams(tabID: key.tab, id: request.id, answer: answer)
        let source = source
        Task {
            do {
                try await source.answerBrowserNative(params)
            } catch {
                Self.log.debug("browser native answer refused: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Test seam: waits until no geometry or input request is in flight.
    func settle() async {
        while let task = geometryTask ?? inputTask { await task.value }
    }

    // MARK: Viewer events

    /// The pointer left the page: the host never learns it, so its link URL is dropped here.
    public func clearStatus() { statusURL = nil }

    private func receive(_ kind: BrowserViewerKind) {
        switch kind {
        case .cursor(let type): cursor = type
        case .caret(let value): caret = value
        case .keyUnhandled(let key): onKeyUnhandled?(key)
        case .status(let url): statusURL = url.isEmpty ? nil : url
        case .swipe(let value): swipe = value.direction == nil ? nil : value
        case .menu(let menu): present(.menu(menu))
        case .fileChooser(let chooser): present(.fileChooser(chooser))
        case .permission(let permission): present(.permission(permission))
        case .nativeCancelled(let id): if pendingNativeUI?.id == id { pendingNativeUI = nil }
        }
    }

    private func contextChanged(to context: UInt32?) {
        let previous = lastContext
        lastContext = context
        guard context != previous else { return }
        contextChanges += 1
        statusURL = nil
        swipe = nil
        let hadBefore = hadContext
        if context == nil {
            pendingNativeUI = nil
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

    /// The surface is this model's (`params.surface` is replaced).
    public func setGeometry(_ params: BrowserGeometryParams) {
        var params = params
        params.surface = key.wireSurface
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

    /// Lets go of every held key and button; the page keeps its focus. A running scroll goes on.
    public func releaseHeld() {
        guard !stopped, contextID != nil else { return }
        var pending = open
        for input in queue { pending.sent(input) }
        for up in pending.closingEdges(scroll: false) { enqueue(up) }
    }

    private func flushFocus() {
        guard !stopped, let wantedFocus, wantedFocus != sentFocus, contextID != nil else { return }
        // The queue is empty of focus here or holds an older value (sentFocus is what was last queued/sent).
        sentFocus = wantedFocus
        if !wantedFocus {
            // The keyboard left the page: their real ups go elsewhere (#373). Held = sent or queued, not let go since.
            var pending = open
            for input in queue { pending.sent(input) }
            for up in pending.modifierUps() { enqueue(up) }
        }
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
        let params = BrowserInputParams(tabID: key.tab, args: input.args(), surface: key.wireSurface)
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
    /// The latest key's mods: the modifier state the page last saw.
    private var keyMods: UInt8 = 0

    mutating func sent(_ input: BrowserHostInput) {
        switch input {
        case .mouse(let m):
            switch m.phase {
            case .down, .drag: buttons[m.button] = m
            case .up: buttons[m.button] = nil
            case .move: break
            }
        case .key(let k):
            keyMods = k.mods
            // Caps Lock is a toggle, never held (#373).
            guard BrowserHostInput.modifierBit(k.code) != BrowserHostInput.capsLock else { return }
            keys[k.code] = k.down ? k : nil
        case .scroll(let s):
            let running = s.phase == .begin || s.phase == .change || s.momentum == .begin || s.momentum == .change
            scroll = running ? s : nil
        default:
            break
        }
    }

    func closingEdges(scroll closesScroll: Bool = true) -> [BrowserHostInput] {
        var edges: [BrowserHostInput] = []
        for m in buttons.values {
            if let up = try? BrowserHostInput.Mouse(phase: .up, button: m.button, x: m.x, y: m.y, mods: m.mods) {
                edges.append(.mouse(up))
            }
        }
        for k in keys.values where BrowserHostInput.modifierBit(k.code) == nil {
            if let up = try? BrowserHostInput.Key(down: false, code: k.code, mods: k.mods) { edges.append(.key(up)) }
        }
        edges += modifierUps()
        if closesScroll, let s = scroll {
            let phaseOpen = s.phase == .begin || s.phase == .change
            if let end = try? BrowserHostInput.Scroll(x: s.x, y: s.y, precise: s.precise, momentum: phaseOpen ? .none : .end,
                                                       phase: phaseOpen ? .end : .none, mods: s.mods) {
                edges.append(.scroll(end))
            }
        }
        return edges
    }

    /// An up per held modifier key (#373; left and right apart), highest bit first, each clearing its bit from the
    /// latest mods (an up is valid only without its own bit).
    func modifierUps() -> [BrowserHostInput] {
        let held = keys.keys.compactMap { code in BrowserHostInput.modifierBit(code).map { (code: code, bit: $0) } }
        var mods = keyMods
        var ups: [BrowserHostInput] = []
        for (code, bit) in held.sorted(by: { ($0.bit, $0.code) > ($1.bit, $1.code) }) {
            mods &= ~bit
            if let up = try? BrowserHostInput.Key(down: false, code: code, mods: mods) { ups.append(.key(up)) }
        }
        return ups
    }
}
