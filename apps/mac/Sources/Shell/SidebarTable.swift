import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UniformTypeIdentifiers

/// One space's sidebar rows in our own `NSTableView` (#1715, ADR 0075), a table row per `SidebarListRow`. Session rows
/// are drawn (`SidebarSessionRowNSView`): a scroll and a session's updates build no SwiftUI. Project and group headers
/// are the SwiftUI views they were, one kept hosting view per row.
///
/// A session row's state (its session, queue slot, landing, typing title) is read per row, outside any SwiftUI update
/// (`Coordinator.refresh`): a session's change redraws its row only, and never re-runs `updateNSView`.
///
/// Drags: a session row is the table's drag source (the payload on the pasteboard, as `.draggable` wrote it); headers
/// keep their SwiftUI `.draggable`. The drop stays SwiftUI's, on this view (`SidebarView.list`); the rows' frames for
/// it come from the table (`SidebarDragTracking.liveFrames`).
struct SidebarTable: NSViewRepresentable {
    struct Actions {
        /// A project header or a run of group headers, as SwiftUI.
        var hosted: (SidebarListRow) -> AnyView
        /// A session row's context menu.
        var menu: (SidebarModel.Row, ProjectID) -> AnyView
        var respond: (SidebarModel.Row) -> ((PermissionDecision) -> Void)?
        var toggleChildren: (SidebarModel.Row) -> Void
        var openParent: (SessionID) -> Void
        /// What follows the pointer while `row` is dragged.
        var dragImage: (SidebarRow) -> NSImage?
        var dragBegan: (SidebarRowID) -> Void
        var dragEnded: () -> Void
    }

    let rows: [SidebarListRow]
    /// The loose projects with air above (`SidebarListRow.separatedProjects`).
    let separated: Set<SidebarRowID>
    let groupTopSpace: CGFloat
    let stackedGroupSpacing: CGFloat
    /// The session rows dimmed by the drag in flight.
    let dimmed: Set<SidebarRowID>
    /// Why session rows can't be dragged now; nil = they can.
    let sessionDragHelp: String?
    /// The same for project headers.
    let projectDragHelp: String?
    /// Room under the last row: the footer card the list ends behind.
    let bottomInset: CGFloat
    /// A change re-reveals the selected row.
    let footerHeight: CGFloat
    let host: HostScope
    let scene: SceneModel
    let scroll: SidebarScroll
    let tracking: SidebarDragTracking
    let actions: Actions
    /// Everything `actions.hosted` draws from beyond the row itself, `separated` and `dimmed`: a header is built again
    /// only when this or its row changes (building them all on every update slowed a session switch, `perf.md`).
    let hostedContext: AnyHashable
    @Environment(\.sidebarPage) private var page

    /// A group header's height, and the floor of a row holding only headers (what the sidebar List gave it).
    static let groupHeaderHeight: CGFloat = 22
    static let groupRowFloor: CGFloat = 32

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = SidebarNSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        // A sidebar's style: its rows keep their side insets.
        table.style = .sourceList
        table.rowSizeStyle = .custom
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.usesAutomaticRowHeights = false
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.allowsTypeSelect = false
        table.focusRingType = .none
        // A click in the sidebar leaves the keyboard where it was (#275).
        table.refusesFirstResponder = true
        table.setDraggingSourceOperationMask(.every, forLocal: true)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityIdentifier("sidebar")
        table.menuProvider = { [weak coordinator = context.coordinator] in coordinator?.menu(forRow: $0) }
        context.coordinator.table = table
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = table
        context.coordinator.start()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let reduceMotion = context.environment.accessibilityReduceMotion
        coordinator.animatesText = Motion.animatesText(reduceMotion: reduceMotion, textMotion: context.environment.textMotion)
        if scrollView.contentInsets.bottom != bottomInset {
            scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }
        coordinator.apply(self, animated: !reduceMotion)
        guard let table = coordinator.table else { return }
        scroll.attach(table, page: page)
        // The shown space's rows are the ones a drop lands on.
        if scroll.page == page { tracking.liveFrames = { [weak coordinator] in coordinator?.frames() ?? [:] } }
    }

    /// What a session row reads beyond its `SidebarModel.Row`: read per row, outside SwiftUI's updates.
    struct Extras: Equatable {
        var fallbackBranch: String?
        var account: SidebarAccountBadge?
        var slot: SlotStatus?
        var landing: SessionLanding?
        var provider: String?
        /// The title typing in; nil = the name, whole.
        var title: String?
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var parent: SidebarTable
        weak var table: SidebarNSTableView?
        var animatesText = false
        private var rows: [SidebarListRow] = []
        private var heights: [CGFloat] = []
        private var index: [SidebarRowID: Int] = [:]
        private var extras: [SessionID: Extras] = [:]
        private var hosted: [SidebarRowID: NSHostingView<AnyView>] = [:]
        private var hostedKeys: [SidebarRowID: HostedKey] = [:]
        private var hostedContext: AnyHashable?
        private var dirty: Set<SessionID> = []
        private var refreshScheduled = false
        /// The window's selection as last read by `followSelection`: never read inside a SwiftUI update.
        private var selected: SceneSelection?
        private var syncing = false
        private var footerHeight: CGFloat?
        private var observers: [any NSObjectProtocol] = []

        init(_ parent: SidebarTable) { self.parent = parent }

        isolated deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }

        /// After the view is made, outside SwiftUI's update: nothing read here re-runs `updateNSView`.
        func start() {
            Task { @MainActor [weak self] in self?.followSelection() }
            // An inactive window's selection is grey (`SidebarSelectionBackground`).
            let names = [
                NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.table?.enumerateAvailableRowViews { rowView, _ in if rowView.isSelected { rowView.needsDisplay = true } }
                    }
                }
            }
            // The provider badge's mode (Settings) is in every row's tooltip and label, and isn't observable.
            badgeMode = Self.storedBadgeMode
            observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, Self.storedBadgeMode != self.badgeMode else { return }
                    self.badgeMode = Self.storedBadgeMode
                    self.markDirty(Array(self.extras.keys))
                }
            })
        }

        private var badgeMode = ""
        private static var storedBadgeMode: String {
            UserDefaults.standard.string(forKey: ProviderBadgeMode.storageKey) ?? ProviderBadgeMode.default.rawValue
        }

        // MARK: Rows

        private var cellWidth: CGFloat { table?.tableColumns.first?.width ?? 0 }

        private func topSpace(of row: SidebarListRow, at position: Int) -> CGFloat {
            if row.headers != nil { return position == 0 ? 0 : parent.groupTopSpace }
            return parent.separated.contains(row.id) ? parent.groupTopSpace : 0
        }

        private func height(of row: SidebarListRow, at position: Int) -> CGFloat {
            let top = topSpace(of: row, at: position)
            if let headers = row.headers {
                let count = CGFloat(headers.count)
                return max(SidebarTable.groupRowFloor, count * SidebarTable.groupHeaderHeight + (count - 1) * parent.stackedGroupSpacing + top)
            }
            guard case .row(let inner) = row else { return SidebarTable.groupRowFloor }
            switch inner {
            case .group: return SidebarTable.groupRowFloor
            case .project: return SidebarMetrics.tile + 2 * SidebarMetrics.headerVerticalPadding + top
            case .session: return spec(of: inner).map { SidebarSessionRowNSView.height(of: $0, width: cellWidth) } ?? SidebarMetrics.sessionRowHeight
            }
        }

        private func spec(of row: SidebarRow) -> SidebarSessionRowSpec? {
            guard case .session(let sessionRow, _, let group, let isLast, let nesting) = row else { return nil }
            let extra = extras[sessionRow.id]
            let content = SidebarRowContent(
                row: sessionRow, fallbackBranch: extra?.fallbackBranch, account: extra?.account, slot: extra?.slot, landing: extra?.landing)
            let leading = SidebarView.projectLeading(grouped: group != nil)
            return SidebarSessionRowSpec(
                content: content, title: extra?.title ?? content.name, provider: extra?.provider,
                leadingInset: sessionRow.isNested
                    ? SidebarMetrics.childTextInset(projectLeading: leading) : SidebarMetrics.sessionTextInset(projectLeading: leading),
                tree: SidebarTreePosition(projectLeading: leading, isLast: isLast, nesting: nesting),
                canRespond: parent.actions.respond(sessionRow) != nil, dragHelp: parent.sessionDragHelp)
        }

        private func configure(_ view: SidebarSessionRowNSView, with row: SidebarRow) {
            guard case .session(let sessionRow, _, _, _, _) = row else { return }
            let actions = parent.actions
            view.onToggleChildren = { actions.toggleChildren(sessionRow) }
            view.onOpenParent = actions.openParent
            view.respond = actions.respond(sessionRow)
            view.spec = spec(of: row)
        }

        /// What a hosted row is built from, with `hostedContext`.
        private struct HostedKey: Equatable {
            let row: SidebarListRow
            let isFirst: Bool
            let separated: Bool
            let dimmed: [Bool]
        }

        private func hostedKey(of row: SidebarListRow, at position: Int) -> HostedKey {
            let ids = row.headers?.map { SidebarRowID.group($0.id) } ?? [row.id]
            return HostedKey(row: row, isFirst: position == 0, separated: parent.separated.contains(row.id), dimmed: ids.map(parent.dimmed.contains))
        }

        private func hostedView(for row: SidebarListRow) -> NSHostingView<AnyView> {
            if let view = hosted[row.id] { return view }
            if let position = index[row.id] { hostedKeys[row.id] = hostedKey(of: row, at: position) }
            let view = NSHostingView(rootView: parent.actions.hosted(row))
            view.sizingOptions = []
            hosted[row.id] = view
            return view
        }

        private func isHosted(_ row: SidebarListRow) -> Bool {
            if case .row(.session) = row { return false }
            return true
        }

        /// Takes the rows of a SwiftUI update. Reads no session, slot or selection: those are followed per row.
        func apply(_ new: SidebarTable, animated: Bool) {
            parent = new
            guard let table else { return }
            let old = rows
            let oldHeights = Dictionary(zip(old.map(\.id), heights), uniquingKeysWith: { first, _ in first })
            rows = new.rows
            index = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            heights = rows.enumerated().map { height(of: $1, at: $0) }

            let contextChanged = new.hostedContext != hostedContext
            hostedContext = new.hostedContext
            for (position, row) in rows.enumerated() where isHosted(row) {
                let key = hostedKey(of: row, at: position)
                guard contextChanged || hostedKeys[row.id] != key else { continue }
                hostedKeys[row.id] = key
                hosted[row.id]?.rootView = new.actions.hosted(row)
            }
            hosted = hosted.filter { index[$0.key] != nil }
            hostedKeys = hostedKeys.filter { index[$0.key] != nil }
            let sessions = Set(rows.compactMap { row -> SessionID? in if case .session(let id) = row.id { id } else { nil } })
            extras = extras.filter { sessions.contains($0.key) }
            markDirty(sessions.filter { extras[$0] == nil })

            syncing = true
            let oldIDs = old.map(\.id), newIDs = rows.map(\.id)
            if old.isEmpty {
                table.reloadData()
            } else if oldIDs != newIDs {
                let animation: NSTableView.AnimationOptions = animated ? .effectFade : []
                table.beginUpdates()
                for change in newIDs.difference(from: oldIDs) {
                    switch change {
                    case .remove(let offset, _, _): table.removeRows(at: IndexSet(integer: offset), withAnimation: animation)
                    case .insert(let offset, _, _): table.insertRows(at: IndexSet(integer: offset), withAnimation: animation)
                    }
                }
                table.endUpdates()
            }
            let resized = IndexSet(rows.enumerated().compactMap { position, row in
                oldHeights[row.id].flatMap { $0 != heights[position] ? position : nil }
            })
            if !resized.isEmpty {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = animated ? Motion.toggleDuration : 0
                    table.noteHeightOfRows(withIndexesChanged: resized)
                }
            }
            table.enumerateAvailableRowViews { rowView, position in
                guard position < self.rows.count else { return }
                let row = self.rows[position]
                (rowView as? SidebarTableRowView)?.fillTopInset = row.headers == nil ? self.topSpace(of: row, at: position) : 0
                rowView.alphaValue = !self.isHosted(row) && new.dimmed.contains(row.id) ? 0.45 : 1
                if case .row(let inner) = row, let view = rowView.view(atColumn: 0) as? SidebarSessionRowNSView {
                    self.configure(view, with: inner)
                }
            }
            syncing = false
            showSelection()

            // The table shrinks from the bottom when the footer grows: keep the selected row in view.
            if let before = footerHeight, before != new.footerHeight, table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
            footerHeight = new.footerHeight
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            row < heights.count ? heights[row] : SidebarMetrics.sessionRowHeight
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("sidebar-row")
            let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? SidebarTableRowView ?? {
                let made = SidebarTableRowView()
                made.identifier = identifier
                return made
            }()
            let listRow = rows[row]
            view.fillTopInset = listRow.headers == nil ? topSpace(of: listRow, at: row) : 0
            view.alphaValue = !isHosted(listRow) && parent.dimmed.contains(listRow.id) ? 0.45 : 1
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let listRow = rows[row]
            guard case .row(let inner) = listRow, case .session = inner else { return hostedView(for: listRow) }
            let identifier = NSUserInterfaceItemIdentifier("session")
            let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? SidebarSessionRowNSView ?? {
                let made = SidebarSessionRowNSView(frame: .zero)
                made.identifier = identifier
                return made
            }()
            configure(view, with: inner)
            return view
        }

        /// A wider or narrower sidebar: a waiting approval's buttons go beside its tool or under it.
        func tableViewColumnDidResize(_ notification: Notification) {
            guard let table else { return }
            var changed = IndexSet()
            for (position, row) in rows.enumerated() {
                guard case .row(let inner) = row, case .session(let sessionRow, _, _, _, _) = inner, sessionRow.pending != nil else { continue }
                let height = height(of: row, at: position)
                if height != heights[position] {
                    heights[position] = height
                    changed.insert(position)
                }
            }
            if !changed.isEmpty { table.noteHeightOfRows(withIndexesChanged: changed) }
        }

        // MARK: Session state

        private func markDirty(_ ids: some Sequence<SessionID>) {
            dirty.formUnion(ids)
            guard !dirty.isEmpty, !refreshScheduled else { return }
            refreshScheduled = true
            // Its own job: never inside a SwiftUI update, whose observation would take these reads as its own.
            Task { @MainActor [weak self] in self?.refresh() }
        }

        private func readExtras(of row: SidebarModel.Row) -> Extras {
            let store = parent.host.store
            let session = store.session(row.id)
            let mode = Self.storedBadgeMode
            let title = parent.host.titleReveals.title(for: row.id, name: row.name, animated: animatesText)
            return Extras(
                fallbackBranch: session.flatMap(SidebarRowInputs.fallbackBranch(of:)),
                account: session.flatMap { sidebarAccount(for: $0, store: store) },
                slot: parent.host.slots.status(for: row.id), landing: store.queuedLanding(of: row.id),
                provider: providerBadge(for: session, store: store, modeRaw: mode)?.name,
                title: title == row.name ? nil : title)
        }

        /// Reads the changed sessions' state again, each under its own observation: the next change of what a row read
        /// marks that row alone.
        private func refresh() {
            refreshScheduled = false
            let ids = dirty
            dirty = []
            guard let table else { return }
            var resized = IndexSet()
            for id in ids {
                guard let position = index[.session(id)], case .row(let inner) = rows[position],
                      case .session(let sessionRow, _, _, _, _) = inner else { continue }
                let read = withObservationTracking {
                    readExtras(of: sessionRow)
                } onChange: { [weak self] in
                    Task { @MainActor in self?.markDirty([id]) }
                }
                guard read != extras[id] else { continue }
                extras[id] = read
                let height = height(of: rows[position], at: position)
                if height != heights[position] {
                    heights[position] = height
                    resized.insert(position)
                }
                if let view = table.view(atColumn: 0, row: position, makeIfNecessary: false) as? SidebarSessionRowNSView {
                    configure(view, with: inner)
                }
            }
            if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
        }

        // MARK: Selection

        private func selection(of row: SidebarListRow) -> SceneSelection? {
            switch row {
            case .row(.session(let sessionRow, _, _, _, _)): .session(sessionRow.id)
            case .row(.project(let section)): .project(section.id)
            case .row(.group), .groupRun: nil
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { selection(of: rows[row]) != nil }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table else { return }
            // A click on no row: the window keeps what it shows.
            guard table.selectedRow >= 0, let picked = selection(of: rows[table.selectedRow]) else { return showSelection() }
            selected = picked
            if parent.scene.selection != picked { parent.scene.selection = picked }
        }

        /// The window's selection, followed outside any SwiftUI body or update.
        private func followSelection() {
            selected = withObservationTracking {
                parent.scene.selection
            } onChange: { [weak self] in
                Task { @MainActor in self?.followSelection() }
            }
            showSelection()
        }

        private func showSelection() {
            guard let table else { return }
            let row: Int? = switch selected {
            case .session(let id)?: index[.session(id)]
            case .project(let id)?: index[.project(id)]
            case nil: nil
            }
            guard (row ?? -1) != table.selectedRow else { return }
            syncing = true
            defer { syncing = false }
            if let row { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) } else { table.deselectAll(nil) }
        }

        // MARK: Menu and drag

        func menu(forRow row: Int) -> NSMenu? {
            guard row >= 0, row < rows.count, case .row(.session(let sessionRow, let project, _, _, _)) = rows[row] else { return nil }
            return NSHostingMenu(rootView: parent.actions.menu(sessionRow, project))
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard case .row(let inner) = rows[row] else { return nil }
            // A group header drags itself (SwiftUI, from its name's button).
            let refused: String? = switch inner {
            case .session: parent.sessionDragHelp
            case .project: parent.projectDragHelp
            case .group: ""
            }
            guard refused == nil, let data = try? JSONEncoder().encode(SidebarDragPayload(id: inner.id)) else { return nil }
            let item = NSPasteboardItem()
            item.setData(data, forType: NSPasteboard.PasteboardType(UTType.percolatorSidebarItem.identifier))
            return item
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            guard let position = rowIndexes.first, case .row(let inner) = rows[position] else { return }
            if let image = parent.actions.dragImage(inner) {
                session.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                    item.setDraggingFrame(CGRect(origin: item.draggingFrame.origin, size: image.size), contents: image)
                }
            }
            parent.actions.dragBegan(inner.id)
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            parent.actions.dragEnded()
        }

        /// The frames of the rows on screen, as `SidebarDragTracking` wants them: where `tracking.list` is, each row's
        /// content (a project's with the air above it, a group header's without).
        func frames() -> [SidebarRowID: CGRect] {
            guard let table, let scrollView = table.enclosingScrollView else { return [:] }
            let origin = parent.tracking.list.origin
            var result: [SidebarRowID: CGRect] = [:]
            let visible = table.rows(in: table.visibleRect)
            guard visible.length > 0 else { return [:] }
            for position in visible.location..<(visible.location + visible.length) where position < rows.count {
                var cell = scrollView.convert(table.frameOfCell(atColumn: 0, row: position), from: table)
                if !scrollView.isFlipped { cell.origin.y = scrollView.bounds.height - cell.maxY }
                cell = cell.offsetBy(dx: origin.x, dy: origin.y)
                let row = rows[position]
                guard let headers = row.headers else {
                    result[row.id] = cell
                    continue
                }
                let count = CGFloat(headers.count)
                let content = count * SidebarTable.groupHeaderHeight + (count - 1) * parent.stackedGroupSpacing
                // A row at its floor centres its header.
                var y = cell.minY + max(topSpace(of: row, at: position), (cell.height - content) / 2)
                for header in headers {
                    result[.group(header.id)] = CGRect(x: cell.minX, y: y, width: cell.width, height: SidebarTable.groupHeaderHeight)
                    y += SidebarTable.groupHeaderHeight + parent.stackedGroupSpacing
                }
            }
            return result
        }
    }
}

/// The sidebar's table: an outline to accessibility, as the List was (`outlines["sidebar"]`), with a row's context menu.
final class SidebarNSTableView: NSTableView {
    var menuProvider: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .outline }

    /// Hosted headers take their own clicks (buttons, menus, drags).
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

/// A sidebar table row: the selected one's fill (`SidebarSelectionBackground`), below any air the row carries on top.
/// The row's content never changes with selection.
final class SidebarTableRowView: NSTableRowView {
    var fillTopInset: CGFloat = 0 {
        didSet { if fillTopInset != oldValue { needsDisplay = true } }
    }

    override var isSelected: Bool {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {}

    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        var fill = bounds.insetBy(dx: SidebarMetrics.selectionInset, dy: 0)
        fill.size.height -= fillTopInset
        if isFlipped { fill.origin.y += fillTopInset }
        let active = NSApp.isActive && window?.isMainWindow == true
        let color = active
            ? NSColor.controlAccentColor.withAlphaComponent(SidebarMetrics.selectionFillOpacity)
            : NSColor.secondaryLabelColor.withAlphaComponent(SidebarMetrics.inactiveSelectionOpacity)
        color.setFill()
        NSBezierPath(roundedRect: fill, xRadius: SidebarMetrics.selectionCornerRadius, yRadius: SidebarMetrics.selectionCornerRadius).fill()
    }
}
