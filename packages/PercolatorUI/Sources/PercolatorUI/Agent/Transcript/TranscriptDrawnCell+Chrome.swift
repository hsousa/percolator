#if os(macOS)
import Accessibility
import AppKit

/// A drawn row's links and native chrome (#739): links hit where they are drawn (a wide table's in its clip view, at its
/// offset), the pointing hand over exactly those rects, a right-click menu (Open Link / Copy Link, then the message's
/// actions) and the message's actions as accessibility actions (VoiceOver reaches them without the strip, as on
/// `MessageChrome`). The action strip itself is the table's overlay (`TranscriptChromeOverlay`).
extension TranscriptDrawnCell {
    /// The row's links as drawn now (its expansion, folds and cuts applied), in cell coordinates; a clip view's are its own.
    var shownLinks: [ShownLink] {
        let x = Self.contentX(width: Double(bounds.width))
        return rowLinks.map { ShownLink(rect: $0.rect.offsetBy(dx: x, dy: 0), url: $0.url, text: $0.text, range: $0.range) }
    }

    /// The link under `point` (cell coordinates): in a shown clip view at its scrolled offset, else the row's.
    func link(at point: CGPoint) -> URL? {
        if let clip = clipViews.first(where: { !$0.isHidden && $0.frame.contains(point) }) {
            return clip.link(at: convert(point, to: clip.documentView))
        }
        return shownLinks.first { $0.rect.contains(point) }?.url
    }

    /// Where the pointing hand shows (`resetCursorRects`).
    var linkCursorRects: [CGRect] { shownLinks.map(\.rect) }

    override func resetCursorRects() {
        for rect in linkCursorRects { addCursorRect(rect, cursor: .pointingHand) }
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu(at: convert(event.locationInWindow, from: nil)) ?? super.menu(for: event)
    }

    /// The right-click menu at `point` (cell coordinates): Copy while the row holds a selection (#740), over a link Open
    /// Link and Copy Link, then the message's actions; nil when there is none of them (the default menu).
    func contextMenu(at point: CGPoint) -> NSMenu? {
        var items: [NSMenuItem] = []
        if selection != nil, let text = selectedText {
            let pasteboard = pasteboard
            items.append(MenuAction.item(String(localized: "Copy", bundle: .module), symbol: "doc.on.doc") {
                pasteboard.setString(text)
            })
        }
        if let url = link(at: point) {
            if !items.isEmpty { items.append(.separator()) }
            if let openLink {
                items.append(MenuAction.item(String(localized: "Open Link", bundle: .module), symbol: "arrow.up.right.square") {
                    openLink(url, false)
                })
            }
            let pasteboard = pasteboard
            items.append(MenuAction.item(String(localized: "Copy Link", bundle: .module), symbol: "link") {
                pasteboard.setString(Self.copiedText(for: url))
            })
        }
        let actions = messageActions?() ?? []
        if !items.isEmpty, !actions.isEmpty { items.append(.separator()) }
        for action in actions {
            let item = MenuAction.item(action.title, symbol: action.symbol, perform: action.perform)
            item.isEnabled = action.isEnabled
            item.toolTip = action.detail
            items.append(item)
        }
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    /// What Copy Link writes: a file link's workspace path, else the URL.
    static func copiedText(for url: URL) -> String {
        if url.scheme == TranscriptFileLinks.scheme, let path = TranscriptFileLinks.path(ofLink: url) { return path }
        return url.absoluteString
    }

    /// A menu item running a closure (its `representedObject` is the target).
    @MainActor final class MenuAction: NSObject {
        let perform: @MainActor () -> Void

        init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }

        static func item(_ title: String, symbol: String, perform: @escaping @MainActor () -> Void) -> NSMenuItem {
            let action = MenuAction(perform)
            let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }

        /// Runs `item`'s action (what choosing it does).
        static func perform(_ item: NSMenuItem) {
            (item.representedObject as? MenuAction)?.perform()
        }

        @objc func run(_ sender: NSMenuItem) { perform() }
    }

    // MARK: Accessibility

    /// A message row: the table overlay shows its strip, the cell carries the strip's elements.
    var hasStrip: Bool { messageActions != nil && (rowLayout?.context.actionStrip ?? 0) > 0 }

    /// The regions that read the row: its own, else one text region over its content (above a message row's strip).
    func accessibleRegions(of layout: RowLayout) -> [AccessibleRegion] {
        layout.regions.isEmpty ? layout.textRegions() : layout.regions
    }

    /// "Sent" with the full send date (`MessageTimestamp.detail`, as the hosted `SentAccessibility`) on a message row.
    var sentContent: [AXCustomContent] {
        guard messageActions != nil, let sentAt else { return [] }
        let detail = MessageTimestamp.detail(sentAt, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent)
        return [AXCustomContent(label: String(localized: "Sent", bundle: .module), value: detail)]
    }

    /// The strip's rect in the cell: where the overlay places it over this row (`MessageStripPlacement`).
    var stripRect: CGRect? {
        guard hasStrip, let layout = rowLayout else { return nil }
        return MessageStripPlacement.rect(rowFrame: bounds, contentX: Self.contentX(width: Double(bounds.width)),
                                          columnWidth: layout.context.width, height: layout.context.actionStrip)
    }

    /// The strip's element at its rect, its items' elements while the toolbar shows (as the SwiftUI strip: a hidden
    /// toolbar's buttons leave the tree, the strip stays); nil on any other row.
    func updateStripElement() -> StripElement? {
        guard let rect = stripRect, let rowID = rowLayout?.id else {
            stripElement = nil
            return nil
        }
        let strip = stripElement ?? StripElement(cell: self)
        stripElement = strip
        strip.rectInCell = rect
        strip.setAccessibilityParent(self)
        strip.setAccessibilityRole(.group)
        strip.setAccessibilityIdentifier("message-toolbar-\(rowID)")
        let report = stripReport ?? MessageStripReport()
        let items = report.isShown ? report.items : []
        if strip.items.map(\.item.id) != items.map(\.id) {
            strip.items = items.map { StripItemElement(cell: self, item: $0) }
        }
        for (element, item) in zip(strip.items, items) {
            element.item = item
            element.rectInCell = item.frame.offsetBy(dx: rect.minX, dy: rect.minY)
            element.setAccessibilityParent(strip)
            element.setAccessibilityIdentifier(item.id)
            element.setAccessibilityLabel(item.label)
            element.setAccessibilityValue(item.value)
            switch item.role {
            case .button(_, let isEnabled):
                element.setAccessibilityRole(.button)
                element.setAccessibilityHelp(item.hint)
                element.setAccessibilityEnabled(isEnabled)
            case .text:
                element.setAccessibilityRole(.staticText)
            }
        }
        strip.setAccessibilityChildren(strip.items)
        return strip
    }

    /// The strip's item or the strip under `point` (cell coordinates).
    func stripHit(_ point: CGPoint) -> Any? {
        guard let strip = stripElement, strip.rectInCell.contains(point) else { return nil }
        return strip.items.first { $0.rectInCell.contains(point) } ?? strip
    }

    /// An element of the cell at a rect in it; its screen frame is computed from the cell each time (the cell is flipped,
    /// scrolls and moves; a stored parent-space frame would be mirrored or stale).
    class CellElement: NSAccessibilityElement {
        weak var cell: TranscriptDrawnCell?
        /// Where it is in the cell's (flipped) coordinates.
        var rectInCell: CGRect = .zero

        init(cell: TranscriptDrawnCell) {
            self.cell = cell
            super.init()
            // An element is disabled by default (#765: XCUITest read a toggle as Disabled, VoiceOver "dimmed"); a strip
            // item sets its own.
            setAccessibilityEnabled(true)
        }

        override func accessibilityFrame() -> NSRect {
            guard let cell else { return .zero }
            // Accessibility calls in on main. A held element frames at the row as it is now (#787): a change since only
            // marked the row.
            MainActor.assumeIsolated { cell.buildAccessibilityChildrenIfNeeded() }
            let rect = rectInCell
            return MainActor.assumeIsolated {
                guard let window = cell.window else { return .zero }
                return window.convertToScreen(cell.convert(rect, to: nil))
            }
        }
    }

    /// A link drawn in a region (#741): its text as the label, its URL; a press opens it as a click does.
    final class LinkElement: CellElement {
        /// In cell coordinates, or the clip's document coordinates for a link in `clip`.
        let link: ShownLink
        /// The clip view drawing it (a wide table's): framed at its scrolled offset each read.
        weak var clip: TranscriptClipView?
        private let inClip: Bool

        var url: URL { link.url }

        init(cell: TranscriptDrawnCell, link: ShownLink, clip: TranscriptClipView? = nil) {
            self.link = link
            self.clip = clip
            inClip = clip != nil
            super.init(cell: cell)
        }

        override var rectInCell: CGRect {
            get {
                guard inClip else { return link.rect }
                guard let cell, let clip else { return .zero }
                let rect = link.rect
                // Accessibility calls in on main.
                return MainActor.assumeIsolated { cell.convert(rect, from: clip.documentView) }
            }
            set { _ = newValue }
        }

        override func accessibilityPerformPress() -> Bool {
            guard let cell else { return false }
            let url = url
            // Accessibility calls in on main.
            return MainActor.assumeIsolated {
                guard let openLink = cell.openLink else { return false }
                openLink(url, false)
                return true
            }
        }
    }

    /// The message strip (`message-toolbar-<row>`): its shown items are its children.
    final class StripElement: CellElement {
        var items: [StripItemElement] = []
    }

    /// A toolbar button or the sent time on the strip; a button's press runs its action.
    final class StripItemElement: CellElement {
        var item: MessageStripReport.Item

        init(cell: TranscriptDrawnCell, item: MessageStripReport.Item) {
            self.item = item
            super.init(cell: cell)
        }

        override func accessibilityPerformPress() -> Bool {
            guard let cell, case .button(let id, true) = item.role else { return false }
            // Accessibility calls in on main.
            return MainActor.assumeIsolated {
                guard let action = (cell.messageActions?() ?? []).first(where: { $0.id == id && $0.isEnabled }) else { return false }
                action.perform()
                if let confirmation = action.confirmation {
                    NSAccessibility.post(element: NSApp?.mainWindow as Any, notification: .announcementRequested,
                                         userInfo: [.announcement: confirmation, .priority: NSAccessibilityPriorityLevel.high.rawValue])
                }
                return true
            }
        }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        (messageActions?() ?? []).filter(\.isEnabled).map { action in
            NSAccessibilityCustomAction(name: action.title) {
                action.perform()
                return true
            }
        }
    }
}

extension TranscriptClipView {
    /// The link under `point` (document coordinates).
    func link(at point: CGPoint) -> URL? { slot?.content.links.first { $0.rect.contains(point) }?.url }
}
#endif
