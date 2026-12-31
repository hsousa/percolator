#if os(macOS)
import AppKit

/// What a click in a drawn row does: a toggle toggles, a picture or file image opens the viewer, a code block's Copy
/// copies, a link opens (#739). Each acts like a button: pressed on it, released on it.
extension TranscriptDrawnCell {
    /// What a press lands on.
    enum Press: Equatable {
        case toggle(key: String, default: Bool)
        case picture(PictureSlot)
        /// A code block's Copy, by its index among the shown ones.
        case copy(Int)
        /// A link (with an opener).
        case link(URL)
        /// A loaded file image (with files): opens the viewer.
        case image(String)
        /// Retry (with `retry`) and Open in Tasks (its task key): native buttons that take no mouse (#765).
        case retry
        case openTask(String)
        /// The merge queue card's Details (#1607).
        case landing
        /// Its Archive Session (#1632).
        case archiveLanding
        /// A diff block's Open in Diff Tab, by its index among the shown ones (#851).
        case openDiff(Int)
        /// A step's output Retry, by its index among the shown ones (#1704).
        case loadOutput(Int)
    }

    /// The loaded file images' fitted frames (cell coordinates), with their paths: what a click opens.
    var imageFrames: [(path: String, rect: CGRect)] {
        guard files != nil, let rowLayout else { return [] }
        let x = Self.contentX(width: Double(bounds.width)), geometry = self.geometry
        var frames: [(path: String, rect: CGRect)] = []
        for placed in rowLayout.pieces where isShown(placed) {
            for case .image(let slot) in placed.layout.decorations {
                // Where the picture draws, cut as the piece is (a fold, a clamp).
                guard let path = slot.path, case .image(let image)? = thumbnail(for: path),
                      let fitted = TranscriptRowPainter.fitted(image, in: slot.rect),
                      let shown = rowLayout.shownRect(fitted, of: placed, in: geometry) else { continue }
                frames.append((path, shown.offsetBy(dx: x, dy: 0)))
            }
        }
        return frames
    }

    /// A click at `point` (cell coordinates): on a toggle it toggles it, on a picture or link it opens it (true), else
    /// nothing.
    @discardableResult
    func click(at point: CGPoint, commandDown: Bool = false) -> Bool {
        guard let target = press(at: point) else { return false }
        return perform(target, commandDown: commandDown)
    }

    private func perform(_ press: Press, commandDown: Bool = false) -> Bool {
        switch press {
        case .link(let url):
            guard let openLink else { return false }
            openLink(url, commandDown)
            return true
        case .image(let path):
            guard let files else { return false }
            files.view(.file(path))
            return true
        case .toggle(let key, let defaultValue):
            onToggle?(key, defaultValue)
            return true
        case .picture(let slot):
            return openPicture(slot)
        case .copy(let index):
            guard index < copyButtons.count, !copyButtons[index].isHidden else { return false }
            copyButtons[index].press()
            return true
        case .retry, .openTask, .landing, .archiveLanding, .openDiff, .loadOutput:
            // The button's own action: one implementation for a click, VoiceOver and the keyboard. Sent, never
            // `performClick` (#825): the press already highlighted it, and `performClick` waits out a second flash in a
            // nested event loop whose leftover HIToolbox block stops the main run loop's next outer run.
            guard let button = button(for: press), !button.isHidden else { return false }
            button.sendAction(button.action, to: button.target)
            return true
        }
    }

    /// The Retry, Open in Tasks, Copy, image, toggle, picture or link under `point` (cell coordinates): the innermost
    /// (last laid out) wins.
    func press(at point: CGPoint) -> Press? {
        guard let rowLayout else { return nil }
        if let retryButton, !retryButton.isHidden, retryButton.frame.contains(point) { return .retry }
        if let openTaskButton, !openTaskButton.isHidden, openTaskButton.frame.contains(point), let openTaskKey {
            return .openTask(openTaskKey)
        }
        if let landingButton, !landingButton.isHidden, landingButton.frame.contains(point) { return .landing }
        if let archiveButton, !archiveButton.isHidden, archiveButton.frame.contains(point) { return .archiveLanding }
        let x = Self.contentX(width: Double(bounds.width))
        if let index = openDiffButtons.firstIndex(where: { !$0.isHidden && $0.frame.contains(point) }) { return .openDiff(index) }
        if let index = loadOutputButtons.firstIndex(where: { !$0.isHidden && $0.frame.contains(point) }) { return .loadOutput(index) }
        if let index = copyButtons.firstIndex(where: { !$0.isHidden && $0.frame.contains(point) }) { return .copy(index) }
        if let image = imageFrames.first(where: { $0.rect.contains(point) }) { return .image(image.path) }
        let point = CGPoint(x: point.x - x, y: point.y)
        if files != nil {
            for case (.picture(let slot), let placed) in shownDecorations()
            where slot.rect.offsetBy(dx: placed.origin.x, dy: placed.origin.y).contains(point) {
                return .picture(slot)
            }
        }
        if let toggle = TranscriptCellPlacement.toggle(
            at: CGPoint(x: point.x + x, y: point.y), in: rowLayout, expansion: shownExpansion, rowExpanded: isExpanded,
            width: Double(bounds.width)) {
            return .toggle(key: toggle.key, default: toggle.defaultValue)
        }
        if openLink != nil, let url = link(at: CGPoint(x: point.x + x, y: point.y)) { return .link(url) }
        return nil
    }

    /// Retry's or Open in Tasks' button for its press; nil for the drawn ones.
    private func button(for press: Press) -> NSButton? {
        switch press {
        case .retry: retryButton
        case .openTask: openTaskButton
        case .landing: landingButton
        case .archiveLanding: archiveButton
        case .openDiff(let index): openDiffButtons.indices.contains(index) ? openDiffButtons[index] : nil
        case .loadOutput(let index): loadOutputButtons.indices.contains(index) ? loadOutputButtons[index] : nil
        default: nil
        }
    }

    /// Opens a picture in the viewer (`TranscriptFiles`); false without files.
    @discardableResult
    func openPicture(_ slot: PictureSlot) -> Bool {
        guard let files else { return false }
        files.view(slot.source, siblings: slot.siblings)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pressed = press(at: point)
        // A double-click's second click opens nothing again (one link open, one viewer per double-click): it selects.
        if event.clickCount > 1, case .link? = pressed { pressed = nil }
        if event.clickCount > 1, case .image? = pressed { pressed = nil }
        // Nor Retry or Open in Tasks (one resend, one open per double-click).
        if event.clickCount > 1, let press = pressed, button(for: press) != nil { pressed = nil }
        pressed.flatMap(button(for:))?.highlight(true)
        // On no control: text selection (#740).
        if pressed == nil {
            beginSelection(at: point, clickCount: event.clickCount, extending: event.modifierFlags.contains(.shift))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let pressed, let button = button(for: pressed) {
            // Pressed while the pointer stays on it, as a native button tracks.
            button.highlight(press(at: convert(event.locationInWindow, from: nil)) == pressed)
        }
        guard selectionDrag != nil else { return super.mouseDragged(with: event) }
        autoscroll(with: event)
        dragSelection(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        if selectionDrag != nil { return endSelection() }
        guard let pressed else { return super.mouseUp(with: event) }
        self.pressed = nil
        button(for: pressed)?.highlight(false)
        if press(at: convert(event.locationInWindow, from: nil)) == pressed {
            _ = perform(pressed, commandDown: event.modifierFlags.contains(.command))
        }
    }
}
#endif
