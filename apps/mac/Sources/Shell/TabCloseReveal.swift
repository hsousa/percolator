import AppKit

/// When a tab's icon gives way to its close button, as in Safari: the tinted tab (selected, in the focused region of
/// the active window) under the pointer, or any tab under it while ⌘ is held. A click on another tab's icon always
/// selects it, or focuses its region.
struct TabCloseReveal: Equatable {
    private(set) var isHovered = false
    private(set) var isOverIcon = false
    var isCommandDown = false
    /// The tab got its tint with the pointer on its icon: the icon stays until the pointer leaves it, so the second
    /// click of a double-click never closes the tab.
    private var keepsIcon = false

    enum Click { case close, select, ignore }

    /// What a click on the close button does. A double-click's second click (`isRepeat`) is ignored: the first may have
    /// closed a tab and put the next one under the pointer. With ⌘ held every click closes.
    func click(isTinted: Bool, isCommandDown: Bool, isRepeat: Bool) -> Click {
        if isCommandDown { return .close }
        if isRepeat || keepsIcon { return .ignore }
        return isTinted ? .close : .select
    }

    func showsClose(isTinted: Bool) -> Bool {
        isHovered && (isCommandDown || (isTinted && !keepsIcon))
    }

    mutating func hovered(_ isHovered: Bool) {
        self.isHovered = isHovered
        if !isHovered {
            isCommandDown = false
            overIcon(false)
        }
    }

    mutating func overIcon(_ isOver: Bool) {
        isOverIcon = isOver
        if !isOver { keepsIcon = false }
    }

    mutating func tintChanged(isTinted: Bool) {
        keepsIcon = isTinted && isOverIcon
    }
}

/// Reports ⌘ going down and up, whichever view has the keys. Runs only while a tab is under the pointer.
@MainActor final class CommandKeyMonitor {
    private var monitor: Any?
    private var report: ((Bool) -> Void)?
    private var reported: Bool?

    /// Reports the key's state now, then each change. Mouse moves carry it too: a release during a menu's or a drag's own
    /// event loop sends no `flagsChanged` here.
    func start(_ report: @escaping (Bool) -> Void) {
        self.report = report
        refresh()
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .mouseMoved]) { [weak self] event in
            let isDown = event.modifierFlags.contains(.command)
            MainActor.assumeIsolated { self?.changed(to: isDown) }
            return event
        }
    }

    func refresh() {
        reported = nil
        changed(to: NSEvent.modifierFlags.contains(.command))
    }

    private func changed(to isDown: Bool) {
        guard reported != isDown else { return }
        reported = isDown
        report?(isDown)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        report = nil
    }
}
