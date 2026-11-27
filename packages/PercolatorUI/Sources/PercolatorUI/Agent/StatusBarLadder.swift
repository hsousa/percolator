/// How the status bar shrinks with its own width (#937): Mac agent views get narrow too, not only iPhone. Each step
/// keeps the previous ones and applies only when the previous doesn't fit; the view picks the first that fits.
/// The mode menu, the gauge and the limit chip never drop.
enum StatusBarLadder: Int, CaseIterable, Comparable, Sendable {
    /// Everything in full.
    case full
    /// The gauge drops the window: `68k / 200k` becomes `68k`.
    case shortGauge
    /// The tasks chip shows only its count (`2 running ›` becomes `2 ›`) and the limit chip drops its shortfall.
    case tasksCount
    /// The model and effort menus merge into one: `Opus · High ▾`, effort as a submenu.
    case mergedSettings
    /// The queue text becomes an icon (the time stays in its tooltip and accessibility value).
    case queueIcon

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var dropsGaugeWindow: Bool { self >= .shortGauge }
    var showsTasksCountOnly: Bool { self >= .tasksCount }
    var mergesSettings: Bool { self >= .mergedSettings }
    var showsQueueAsIcon: Bool { self >= .queueIcon }
}
