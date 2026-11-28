/// How the composer's toolbar row shrinks with its own width (#1071): each step keeps the previous ones and applies only
/// when the previous doesn't fit; the view picks the first that fits. `+`, Stop and Send never go, nor do warnings.
enum ComposerToolbarLadder: Int, CaseIterable, Comparable, Sendable {
    /// Everything in full.
    case full
    /// ① The settings compact: model and effort merge into one menu, the mode menu shows only its glyph.
    case glyphSettings
    /// ② The background-tasks count hides (the task card still has it).
    case hidesTasks
    /// ③ The context ring hides while context is normal.
    case hidesRing

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var compactsSettings: Bool { self >= .glyphSettings }
    var hidesTasksCount: Bool { self >= .hidesTasks }
    var hidesNormalRing: Bool { self >= .hidesRing }
}

/// The toolbar row's live status (#1071), one item: at rest only the context ring; warning/critical add the figure and the
/// level's tint (critical also "Compact"); a warning plan limit merges in (⚠ + its figure). A critical plan limit (behind
/// pace or in force) keeps its own chip. Running background tasks show as a count badge.
struct LiveStatus: Equatable, Sendable {
    /// The gauge item draws at all (the provider reports usage and something is left to show at this step).
    var showsGauge = false
    var showsRing = false
    /// The context figure, only at warning/critical: "84%".
    var figure: String?
    /// The context level (the ring's and figure's tint).
    var level: StatusBarModel.Level = .normal
    /// Critical context: the item says "Compact".
    var showsCompact = false
    /// A warning plan limit merged into the item: "5-hour 70%".
    var mergedLimit: String?
    /// A critical plan limit's own chip.
    var limitChip: StatusBarModel.LimitChip?
    /// Running background tasks; nil hides the badge.
    var tasksBadge: Int?
    /// The gauge item's accessibility value: the gauge's, then the merged limit's.
    var spoken = ""

    init(_ model: StatusBarModel, runningTasks: Int, step: ComposerToolbarLadder) {
        tasksBadge = runningTasks > 0 && !step.hidesTasksCount ? runningTasks : nil
        guard model.showsUsage else { return }
        level = model.level
        figure = level == .normal ? nil : model.gaugeText
        showsCompact = level == .critical
        showsRing = !(step.hidesNormalRing && level == .normal)
        if let chip = model.limitChip {
            if chip.level == .warning { mergedLimit = chip.shortText } else { limitChip = chip }
        }
        showsGauge = showsRing || figure != nil || mergedLimit != nil
        spoken = [model.gaugeSpoken, mergedLimit == nil ? nil : model.limitChip?.spoken]
            .compactMap(\.self).joined(separator: ", ")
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
