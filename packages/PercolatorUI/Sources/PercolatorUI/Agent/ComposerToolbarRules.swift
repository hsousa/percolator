/// How the composer's toolbar row shrinks with its own width (#1071): each step keeps the previous ones and applies only
/// when the previous doesn't fit; the view picks the first that fits. `+`, Stop and Send never go, nor does a plan limit
/// in force.
enum ComposerToolbarLadder: Int, CaseIterable, Comparable, Sendable {
    /// Everything in full.
    case full
    /// ① The settings compact: model and effort merge into one menu, the mode menu shows only its glyph.
    case glyphSettings
    /// ② The context figure hides: the ring alone. The background-tasks badge never hides (#926, #849): it is the row's
    /// only way to the tasks, and an iPhone's row sits at a narrow step.
    case ringOnly
    /// ③ A plan limit's chip shows its figure alone ("91%", the glyph keeps the level): a folded foldable's cover screen
    /// or a small iPhone leaves the row too little for "Weekly 91%". A limit in force keeps its text.
    case limitFigure

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var compactsSettings: Bool { self >= .glyphSettings }
    var hidesContextFigure: Bool { self >= .ringOnly }
    var limitFigureOnly: Bool { self >= .limitFigure }
}

/// The toolbar row's live status (#1071): the context gauge (a neutral ring and "68k / 200k", never tinted by level), a
/// plan limit's chip only while it is critical (behind pace or in force), and running background tasks as a count badge.
struct LiveStatus: Equatable, Sendable {
    /// The gauge draws at all (the provider reports usage).
    var showsGauge = false
    /// The context figure beside the ring: "68k / 200k", "68k", a dash before the first reply; nil at the ring-only step.
    var figure: String?
    /// A critical plan limit's own chip.
    var limitChip: StatusBarModel.LimitChip?
    /// The limit chip's text at this step.
    var limitText: String?
    /// Running background tasks; nil hides the badge.
    var tasksBadge: Int?
    /// The gauge's accessibility value.
    var spoken = ""

    init(_ model: StatusBarModel, runningTasks: Int, step: ComposerToolbarLadder) {
        tasksBadge = runningTasks > 0 ? runningTasks : nil
        guard model.showsUsage else { return }
        showsGauge = true
        figure = step.hidesContextFigure ? nil : model.gaugeFigure
        if let chip = model.limitChip, chip.level == .critical {
            limitChip = chip
            limitText = step.limitFigureOnly ? chip.figureText : chip.shortText
        }
        spoken = model.gaugeSpoken
    }
}

extension StatusBarModel {
    /// The mode menu's glyph on a compact toolbar (#1071): an SF Symbol per permission mode; another provider's mode (or
    /// none yet) a generic one.
    static func modeSymbol(_ mode: String?) -> String {
        switch mode.map(normalizedMode) {
        case "manual": "hand.raised"
        case "acceptEdits": "pencil"
        case "plan": "diamond"
        case "auto": "wand.and.stars"
        case "bypassPermissions": "exclamationmark.triangle"
        default: "slider.horizontal.3"
        }
    }
}
