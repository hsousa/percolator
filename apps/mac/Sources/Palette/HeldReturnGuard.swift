import AppKit

/// ⌘Return that closed a palette never reaches the window behind it: there it allows a pending request. Takes the held
/// key's repeats and a quick second press; the first other key press ends it.
@MainActor final class HeldReturnGuard {
    private static var active: HeldReturnGuard?
    private var last: TimeInterval
    private var monitor: Any?

    init(pressedAt timestamp: TimeInterval) { last = timestamp }

    /// Guards from now on, after a palette that last got ⌘Return at `timestamp`.
    static func start(pressedAt timestamp: TimeInterval) {
        active?.stop()
        let held = HeldReturnGuard(pressedAt: timestamp)
        active = held
        held.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let taken = MainActor.assumeIsolated {
                if held.takes(event) { return true }
                held.stop()
                return false
            }
            return taken ? nil : event
        }
    }

    /// Whether `event` still belongs to the press that closed the palette.
    func takes(_ event: NSEvent) -> Bool {
        guard Self.isCommandReturn(event), event.isARepeat || event.timestamp - last < NSEvent.doubleClickInterval else { return false }
        last = event.timestamp
        return true
    }

    static func isCommandReturn(_ event: NSEvent) -> Bool {
        event.type == .keyDown && [36, 76].contains(event.keyCode)
            && event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if Self.active === self { Self.active = nil }
    }
}
