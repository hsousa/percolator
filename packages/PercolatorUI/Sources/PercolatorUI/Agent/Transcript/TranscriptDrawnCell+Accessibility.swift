#if os(macOS)
import Accessibility
import AppKit

/// A drawn row's accessibility (#741): regions, links, images, the strip's elements, hit testing, send date.
extension TranscriptDrawnCell {
    // MARK: Accessibility (#741)

    /// Every row is a group: its regions in reading order, each with its links, its native views beside them, built
    /// when asked for (`buildAccessibilityChildrenIfNeeded`).
    func updateAccessibility() {
        guard rowLayout != nil else { return }
        // A group: its regions and native views are its children (an ignored container hides views listed in it).
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(nil)
        setAccessibilityValue(nil)
    }

    /// Whether `key` shows expanded (its fold's default when unset).
    func isExpanded(_ key: String) -> Bool {
        expansion[key] ?? rowLayout?.folds.first { $0.key == key }?.expandsByDefault ?? false
    }

    /// A toggle region's key and default.
    func toggleTarget(_ region: AccessibleRegion) -> (String, Bool)? {
        guard let rowLayout else { return nil }
        let key = region.key ?? rowLayout.expansionID
        return (key, rowLayout.folds.first { $0.key == key }?.expandsByDefault ?? false)
    }

    /// The row changed (placement, strip report, image state): its elements are built again when next asked for
    /// (#787: building them per placement cost every switch and scroll, read or not). A client that read the row since
    /// its last change is told to read again; a row nobody read, or out of a window, tells nobody.
    func invalidateAccessibilityChildren() {
        guard !accessibilityStale else { return }
        accessibilityStale = true
        if window != nil { postAccessibility(self, .layoutChanged) }
    }

    /// Builds the row's elements if it changed since they were built. Every way accessibility reads them calls this
    /// first: the children, a hit test, an element's frame.
    func buildAccessibilityChildrenIfNeeded() {
        guard accessibilityStale, rowLayout != nil else { return }
        accessibilityStale = false
        accessibilityBuilds += 1
        updateAccessibilityChildren()
    }

    override func accessibilityChildren() -> [Any]? {
        buildAccessibilityChildrenIfNeeded()
        return super.accessibilityChildren()
    }

    override func accessibilityVisibleChildren() -> [Any]? {
        buildAccessibilityChildrenIfNeeded()
        return super.accessibilityVisibleChildren()
    }

    override func accessibilityChildrenInNavigationOrder() -> [any NSAccessibilityElementProtocol]? {
        buildAccessibilityChildrenIfNeeded()
        return super.accessibilityChildrenInNavigationOrder()
    }

    /// The region elements for the current state, at their frames in the cell, each with its links, then the shown
    /// native views. Only through `buildAccessibilityChildrenIfNeeded`.
    private func updateAccessibilityChildren() {
        guard let rowLayout else { return }
        let x = Self.contentX(width: Double(bounds.width))
        let geometry = self.geometry
        // Folded-away regions aren't elements, nor a thought collapsed, nor an image still loading; the rest as drawn now.
        let shown = accessibleRegions(of: rowLayout).filter { region in
            guard !geometry.hides(top: region.rect.minY, bottom: region.rect.maxY), !region.expandedOnly || isExpanded else {
                return false
            }
            if case .image(let slot) = region.kind { return imageState(slot) != nil }
            return true
        }
        if regionsFor?.id != rowLayout.id || regionsFor?.version != rowLayout.version || regionElements.count != shown.count
            || zip(regionElements, shown).contains(where: { ($0 as? RegionElement)?.region != $1 }) {
            regionElements = shown.map { RegionElement(cell: self, region: $0) }
            regionsFor = (rowLayout.id, rowLayout.version)
        }
        for case let (element as RegionElement, region) in zip(regionElements, shown) {
            element.region = region
            element.setAccessibilityParent(self)
            element.setAccessibilityIdentifier(region.id)
            let expanded = region.kind == .toggle ? isExpanded(region.key ?? rowLayout.expansionID) : isExpanded
            element.rectInCell = geometry.rect(region.rect(expanded: expanded)).offsetBy(dx: x, dy: 0)
            let text = region.text(expanded: expanded)
            switch region.kind {
            case .text:
                element.setAccessibilityRole(.staticText)
                element.setAccessibilityValue(text)
            case .picture:
                element.setAccessibilityRole(.button)
                element.setAccessibilityLabel(text)
            case .toggle:
                element.setAccessibilityRole(.button)
                element.setAccessibilityLabel(text)
                element.setAccessibilityValue(region.toggleValue(expanded: expanded))
            case .image(let slot):
                configureImage(element, slot: slot)
            case .container:
                element.setAccessibilityRole(.group)
                let child = element.textChild ?? RegionElement(cell: self, region: region)
                element.textChild = child
                child.region = region
                child.rectInCell = region.textRect.map { geometry.rect($0).offsetBy(dx: x, dy: 0) } ?? element.rectInCell
                child.setAccessibilityParent(element)
                child.setAccessibilityRole(.staticText)
                child.setAccessibilityValue(text)
            }
        }
        let topLevel = nestInContainers()
        placeLinkElements()
        var views: [NSView] = []
        if let retryButton, !retryButton.isHidden { views.append(retryButton) }
        if let openTaskButton, !openTaskButton.isHidden { views.append(openTaskButton) }
        if let landingButton, !landingButton.isHidden { views.append(landingButton) }
        if let archiveButton, !archiveButton.isHidden { views.append(archiveButton) }
        if let attachmentRow, !attachmentRow.isHidden { views += attachmentRow.tiles }
        views += openDiffButtons.filter { !$0.isHidden } as [NSView]
        views += loadOutputButtons.filter { !$0.isHidden } as [NSView]
        views += copyButtons.filter { !$0.isHidden } as [NSView]
        views.forEach { $0.setAccessibilityParent(self) }
        setAccessibilityChildren(topLevel + views + (updateStripElement().map { [$0] } ?? []))
    }

    /// A container's later regions laid out inside it (an answered card's entries) become its children, as
    /// `QuestionRecordBlock`'s group holds them (#766): as the cell's, they were siblings under the group's frame and
    /// XCUITest found only a toggle's edge uncovered. Returns the cell's own region elements.
    private func nestInContainers() -> [NSAccessibilityElement] {
        let regions = regionElements.compactMap { $0 as? RegionElement }
        regions.forEach { $0.nested = [] }
        var topLevel: [NSAccessibilityElement] = []
        var container: RegionElement?
        for element in regions {
            if let container, container.region.rect.insetBy(dx: -0.5, dy: -0.5).contains(element.region.rect) {
                container.nested.append(element)
                element.setAccessibilityParent(container)
                continue
            }
            container = element.region.kind == .container ? element : nil
            topLevel.append(element)
        }
        return topLevel
    }

    /// What a file image region is now (`InlineFileImage`): loaded = a button opening the viewer at the fitted picture,
    /// unreadable = a note; nil while it loads (no element).
    private func imageState(_ slot: InlineImageSlot) -> Thumbnail? {
        switch thumbnail(for: slot.path ?? "") {
        case .image(let image): .image(image)
        case .unavailable: .unavailable
        case .loading, nil: nil
        }
    }

    private func configureImage(_ element: RegionElement, slot: InlineImageSlot) {
        element.setAccessibilityHelp(slot.path ?? slot.name)
        if imageState(slot) == .unavailable {
            element.setAccessibilityIdentifier("inline-image-unavailable")
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel(nil)
            element.setAccessibilityValue(String(localized: "Image unavailable", bundle: .module))
            return
        }
        element.setAccessibilityIdentifier("inline-image-\(slot.path ?? "")")
        element.setAccessibilityRole(.button)
        element.setAccessibilityLabel(slot.name)
        element.setAccessibilityValue(nil)
        if let frame = imageFrames.first(where: { $0.path == slot.path }) { element.rectInCell = frame.rect }
    }

    /// Each shown link as one element (a wrapped link's lines are one, at its first line) under the region it sits in:
    /// the row's links, then each clip view's (a wide table's, framed at its scrolled offset). Kept while the same links
    /// show (VoiceOver keeps its focus).
    private func placeLinkElements() {
        let regions = regionElements.compactMap { $0 as? RegionElement }
        var placed: [ObjectIdentifier: [(link: ShownLink, clip: TranscriptClipView?)]] = [:]
        func place(_ link: ShownLink, at rect: CGRect, clip: TranscriptClipView?) {
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            // The innermost region: later ones lie on top (an answered card's entries inside its group).
            let owner = regions.last { $0.rectInCell.contains(centre) }
                ?? regions.min { abs($0.rectInCell.midY - centre.y) < abs($1.rectInCell.midY - centre.y) }
            guard let owner else { return }
            placed[ObjectIdentifier(owner), default: []].append((link, clip))
        }
        for link in Self.joined(shownLinks) { place(link, at: link.rect, clip: nil) }
        for clip in clipViews where !clip.isHidden {
            for link in Self.joined(clip.slot?.content.links ?? []) {
                // Matched unscrolled (where a table's cell regions are), framed scrolled.
                place(link, at: link.rect.offsetBy(dx: clip.frame.minX, dy: clip.frame.minY), clip: clip)
            }
        }
        for region in regions {
            let links = placed[ObjectIdentifier(region)] ?? []
            if region.linkElements.map(\.link) != links.map(\.link)
                || zip(region.linkElements, links).contains(where: { $0.clip !== $1.clip }) {
                region.linkElements = links.map { LinkElement(cell: self, link: $0.link, clip: $0.clip) }
            }
            for element in region.linkElements {
                element.setAccessibilityParent(region)
                element.setAccessibilityRole(.link)
                element.setAccessibilityLabel(element.link.text)
                element.setAccessibilityURL(element.link.url)
                // As a SwiftUI `Text` link run: UI tests read the URL as its identifier.
                element.setAccessibilityIdentifier(element.link.url.absoluteString)
            }
            let children: [NSAccessibilityElement] = (region.textChild.map { [$0] } ?? []) + region.linkElements + region.nested
            region.setAccessibilityChildren(children.isEmpty ? nil : children)
        }
    }

    /// One per link: a wrapped link's lines joined (its first line's rect, the whole text).
    static func joined(_ links: [ShownLink]) -> [ShownLink] {
        var result: [ShownLink] = []
        for link in links {
            if let last = result.last, last.continues(into: link) {
                result[result.count - 1] = ShownLink(rect: last.rect, url: last.url, text: last.text + link.text,
                                                     range: NSUnionRange(last.range, link.range))
            } else {
                result.append(link)
            }
        }
        return result.map {
            ShownLink(rect: $0.rect, url: $0.url, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), range: $0.range)
        }
    }

    /// The region under a screen point, else the default (a native view, the cell).
    override nonisolated func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // Accessibility calls in on main; the element only goes back to it.
        nonisolated(unsafe) var hit: Any?
        MainActor.assumeIsolated { hit = regionHitTest(point) }
        return hit
    }

    private func regionHitTest(_ point: NSPoint) -> Any? {
        buildAccessibilityChildrenIfNeeded()
        guard let window, !regionElements.isEmpty || stripElement != nil else { return super.accessibilityHitTest(point) }
        let inCell = convert(window.convertPoint(fromScreen: point), from: nil)
        if let hit = stripHit(inCell) { return hit }
        for view in [retryButton as NSView?, openTaskButton, landingButton, archiveButton] + (attachmentRow?.tiles ?? []).map({ $0 as NSView? })
            + copyButtons.map({ $0 as NSView? }) + openDiffButtons.map({ $0 as NSView? })
            + loadOutputButtons.map({ $0 as NSView? }) {
            guard let view, !view.isHidden, view.convert(view.bounds, to: self).contains(inCell) else { continue }
            return view
        }
        // A link over its region; a toggle over the bubble it sits in: later regions are on top.
        let regions = regionElements.compactMap { $0 as? RegionElement }
        if let link = regions.lazy.flatMap(\.linkElements).first(where: { $0.rectInCell.contains(inCell) }) { return link }
        let hit = regions.reversed().first { $0.rectInCell.contains(inCell) }
        return hit ?? super.accessibilityHitTest(point)
    }

    /// The regions' elements, built as accessibility would read them (for tests).
    var accessibilityRegions: [NSAccessibilityElement] {
        buildAccessibilityChildrenIfNeeded()
        return regionElements
    }

    /// A region as an element; a toggle's press toggles the row. Its screen frame is computed from the cell each time
    /// (the cell is flipped, scrolls and moves; a stored parent-space frame would be mirrored or stale).
    final class RegionElement: CellElement, AXCustomContentProvider {
        var region: AccessibleRegion
        /// A container's text element.
        var textChild: RegionElement?
        /// A container's regions laid out inside it (`nestInContainers`).
        var nested: [RegionElement] = []
        /// The links drawn in it, in reading order.
        var linkElements: [LinkElement] = []

        /// The message's send date ("Sent", as the hosted `SentAccessibility`) on a message row's regions.
        var accessibilityCustomContent: [AXCustomContent]! {
            get {
                guard let cell else { return [] }
                // Accessibility calls in on main; the content only goes back to it.
                nonisolated(unsafe) var content: [AXCustomContent] = []
                MainActor.assumeIsolated { content = cell.sentContent }
                return content
            }
            // Nobody sets it: the content follows the cell's row.
            set { _ = newValue }
        }

        /// The message's actions wherever VoiceOver lands in its row (#739).
        override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
            // Accessibility calls in on main; the actions only go back to it.
            guard let cell else { return nil }
            nonisolated(unsafe) var actions: [NSAccessibilityCustomAction]?
            MainActor.assumeIsolated { actions = cell.accessibilityCustomActions() }
            return actions
        }

        init(cell: TranscriptDrawnCell, region: AccessibleRegion) {
            self.region = region
            super.init(cell: cell)
        }

        override func accessibilityPerformPress() -> Bool {
            // Accessibility calls in on main.
            guard let cell else { return false }
            let region = region
            return MainActor.assumeIsolated {
                switch region.kind {
                case .toggle:
                    guard let (key, defaultValue) = cell.toggleTarget(region) else { return false }
                    cell.onToggle?(key, defaultValue)
                    return true
                case .picture(let slot):
                    return cell.openPicture(slot)
                case .image(let slot):
                    guard let path = slot.path, case .image? = cell.thumbnail(for: path), let files = cell.files else {
                        return false
                    }
                    files.view(.file(path))
                    return true
                case .text, .container:
                    return false
                }
            }
        }
    }
}
#endif
