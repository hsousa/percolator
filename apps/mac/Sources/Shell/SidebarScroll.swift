import AppKit
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The sidebar List's `NSTableView`: which List rows are on screen, and an animated scroll to one. AppKit because a
/// List's `ScrollViewReader` doesn't animate on macOS and no SwiftUI API reports its visible rows. A table row is a
/// List row, by index.
@MainActor @Observable final class SidebarScroll {
    /// The rows whose middle is clear of the toolbar and the footer; nil until the table is known. During a scroll, those
    /// from before it, until it rests: what follows them draws in the window's hosting view, and AppKit answers an update
    /// there with a layout and new drag regions (a walk of every view), which halved the frames (#1652).
    private(set) var visibleRows: Range<Int>?
    @ObservationIgnored private weak var table: NSTableView?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// A reveal asked for before the table was known (a restored selection).
    @ObservationIgnored private var pending: Int?
    @ObservationIgnored private var measureScheduled = false
    /// Waits for the scroll in progress to rest; nil at rest.
    @ObservationIgnored private var rest: Task<Void, Never>?
    /// Counts the scroll's moves: one during the wait starts it over.
    @ObservationIgnored private var moves = 0
    @ObservationIgnored private let clock: any Clock<Duration>
    /// The space whose List this is about: another that is there too (`SpacePager`, a swipe) doesn't count.
    @ObservationIgnored private(set) var page: SpaceID?
    /// Every page's table while it lives: one that was there before it is shown has no new row to say so.
    @ObservationIgnored private var tables: [SpaceID?: WeakTable] = [:]

    private struct WeakTable { weak var table: NSTableView? }

    /// Room left around a revealed row, so an update hint doesn't cover it.
    private static let margin: CGFloat = 32
    /// How long the List stands still before the scroll counts as over (the transcript's `chromeScrollRest`).
    static let scrollRest: Duration = .milliseconds(100)

    init(clock: any Clock<Duration> = ContinuousClock()) { self.clock = clock }

    /// `page`'s List shows from now on.
    func show(_ page: SpaceID?) {
        guard page != self.page else { return }
        tables = tables.filter { $0.value.table?.window != nil }
        self.page = page
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        rest?.cancel()
        rest = nil
        table = nil
        pending = nil
        if let known = tables[page]?.table { attach(known, page: page) }
        // Not now: this runs inside the sidebar's update. No table yet: no visible rows either.
        measureSoon()
    }

    /// Whether `page`'s List has made rows.
    func hasRows(_ page: SpaceID?) -> Bool { tables[page]?.table != nil }

    /// Called by every row's probe. Rows arriving in a List shorter than its view move no bounds and no frame, so each
    /// call measures again.
    func attach(_ table: NSTableView, page: SpaceID? = nil) {
        if tables[page]?.table !== table { tables[page] = WeakTable(table: table) }
        guard page == self.page else { return }
        guard table !== self.table else { return measureSoon() }
        guard let clip = table.enclosingScrollView?.contentView else { return }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        self.table = table
        clip.postsBoundsChangedNotifications = true
        table.postsFrameChangedNotifications = true
        observers = [
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled() }
            },
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: table, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.measureSoon() }
            },
        ]
        if let row = pending { reveal(row, animated: false) }
        measureSoon()
    }

    /// Scrolls the least that shows `row` whole; nothing when it already is.
    func reveal(_ row: Int, animated: Bool = true) {
        guard let table, let scrollView = table.enclosingScrollView else {
            pending = row
            return
        }
        pending = nil
        guard row >= 0, row < table.numberOfRows else { return }
        let clip = scrollView.contentView
        let insets = clip.contentInsets
        let frame = table.convert(table.rect(ofRow: row), to: clip)
        let top = clip.bounds.minY + insets.top
        let bottom = clip.bounds.maxY - insets.bottom
        var target = clip.bounds
        if frame.minY < top {
            target.origin.y = frame.minY - insets.top - Self.margin
        } else if frame.maxY > bottom {
            target.origin.y = frame.maxY - clip.bounds.height + insets.bottom + Self.margin
        } else {
            return
        }
        let origin = clip.constrainBoundsRect(target).origin
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? Motion.toggleDuration : 0
            context.allowsImplicitAnimation = animated
            clip.animator().setBoundsOrigin(origin)
        }
        scrollView.reflectScrolledClipView(clip)
    }

    private func scrolled() {
        moves += 1
        guard rest == nil else { return }
        rest = Task { [weak self, clock] in
            var seen = 0
            while let moves = self?.moves, moves != seen {
                seen = moves
                do { try await clock.sleep(for: Self.scrollRest) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.rest = nil
            self.measure()
        }
    }

    /// After the current layout pass: a notification may arrive from inside a SwiftUI update. A scroll in progress
    /// measures once it rests.
    private func measureSoon() {
        guard !measureScheduled, rest == nil else { return }
        measureScheduled = true
        Task { @MainActor [weak self] in
            self?.measureScheduled = false
            self?.measure()
        }
    }

    private func measure() {
        guard let table, let clip = table.enclosingScrollView?.contentView else {
            if visibleRows != nil { visibleRows = nil }
            return
        }
        let insets = clip.contentInsets
        let area = (clip.bounds.minY + insets.top)...(clip.bounds.maxY - insets.bottom)
        let shown = (0..<table.numberOfRows).filter { area.contains(table.convert(table.rect(ofRow: $0), to: clip).midY) }
        let range = shown.first.flatMap { first in shown.last.map { first..<($0 + 1) } }
        if range != visibleRows { visibleRows = range }
    }
}

/// Hands the List's table to `SidebarScroll` from a row's background, as its space's (`\.sidebarPage`).
struct SidebarScrollProbe: NSViewRepresentable {
    let scroll: SidebarScroll

    final class Probe: NSView {
        var scroll: SidebarScroll?
        var page: SpaceID?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            guard window != nil else { return }
            let table = sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? NSTableView }.first
            if let table { scroll?.attach(table, page: page) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.scroll = scroll
        view.page = context.environment.sidebarPage
        view.attach()
    }
}

/// Brings the window's selection into view each time it changes (⌘K, ⇧⌘[ / ⇧⌘], a new session). A row that isn't listed
/// yet (a session just created, a group still expanding) is revealed when it is. Its own view: it reads the selection,
/// which the List body never does (#633).
struct SidebarSelectionReveal: View {
    let scene: SceneModel
    let scroll: SidebarScroll
    let rows: [SidebarRowID]
    /// The selection last brought into view: collapsing and expanding around it later never scrolls.
    @State private var revealed: SidebarRowID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Anchor: Equatable {
        let selected: SidebarRowID?
        let index: Int?
    }

    var body: some View {
        let selected: SidebarRowID? = switch scene.selection {
        case .session(let id)?: .session(id)
        case .project(let id)?: .project(id)
        case nil: nil
        }
        Color.clear
            .onChange(of: Anchor(selected: selected, index: selected.flatMap { rows.firstIndex(of: $0) }), initial: true) { _, anchor in
                if anchor.selected != revealed { revealed = nil }
                guard revealed == nil, let index = anchor.index else { return }
                revealed = anchor.selected
                // After the List has taken the rows of this update.
                Task { @MainActor in scroll.reveal(index, animated: !reduceMotion) }
            }
    }
}

/// The pills over the List's ends while rows with news are scrolled out of view. Its own view: only it follows the
/// scroll position.
struct SidebarUpdateHints: View {
    let scroll: SidebarScroll
    let updates: [SidebarHiddenUpdates.Update?]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hidden = SidebarHiddenUpdates(updates: updates, visible: scroll.visibleRows)
        VStack {
            if let above = hidden.above {
                pill(above, edge: .top)
            }
            Spacer(minLength: 0)
            if let below = hidden.below {
                pill(below, edge: .bottom)
            }
        }
        .padding(.vertical, Spacing.s)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hidden)
    }

    private func pill(_ side: SidebarHiddenUpdates.Side, edge: VerticalEdge) -> some View {
        SidebarUpdatesPill(side: side, edge: edge) { scroll.reveal(side.target, animated: !reduceMotion) }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: edge == .top ? .top : .bottom)))
    }
}
