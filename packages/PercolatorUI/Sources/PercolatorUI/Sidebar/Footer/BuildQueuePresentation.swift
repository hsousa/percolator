/// The queue popover's state (#1378): open or not, and the row whose detail shows beside the list. Pure.
public struct BuildQueuePresentation: Equatable, Sendable {
    public enum Selection: Hashable, Sendable {
        /// A job's id.
        case job(String)
        /// A booted simulator's udid.
        case simulator(String)
    }

    public private(set) var isOpen = false
    /// nil: only the list.
    public private(set) var selection: Selection?

    /// A click on the card first dismisses the popover (it closes on any click outside), then reaches the card's button:
    /// within this of a dismissal the click belongs to it.
    static let dismissGrace: Duration = .milliseconds(500)
    private var dismissedAt: ContinuousClock.Instant?

    public init() {}

    public mutating func open() { isOpen = true }

    /// A link asked for `row`: opens on its detail (never hides it, as a second click on the row would).
    public mutating func show(_ row: Selection) {
        isOpen = true
        selection = row
    }

    /// The card was clicked: opens the queue, or closes it when it shows (or this same click just dismissed it).
    public mutating func toggle(at now: ContinuousClock.Instant) {
        let dismissed = dismissedAt
        dismissedAt = nil
        if isOpen { return close() }
        if let dismissed, now - dismissed < Self.dismissGrace { return }
        open()
    }

    /// The system closed the popover (Esc, a click outside).
    public mutating func dismissed(at now: ContinuousClock.Instant) {
        guard isOpen else { return }
        close()
        dismissedAt = now
    }

    /// Opens on the list the next time.
    public mutating func close() {
        isOpen = false
        selection = nil
    }

    /// A clicked row: shows its detail, or hides it when it already shows.
    public mutating func select(_ row: Selection) {
        guard isOpen else { return }
        selection = selection == row ? nil : row
    }

    /// Drops the detail of a row that left the list, and closes with the card (`isVisible`), so neither comes back by
    /// itself.
    public mutating func reconcile(isVisible: Bool, jobs: [String], simulators: [String]) {
        guard isVisible else { return close() }
        switch selection {
        case .job(let id) where !jobs.contains(id): selection = nil
        case .simulator(let udid) where !simulators.contains(udid): selection = nil
        default: break
        }
    }
}
