import Foundation
import PercolatorProtocol

/// How an account's usage fares against the time in each window: every usage colour (#1050) and the usage popovers'
/// headline (#826). Pure.
///
/// A window's headroom is the quota left over the time left, both as of its record time (`AccountUsage.updatedAt`, the
/// per-model ones `modelWeeklyRecordedAt`; not now: the figure is that moment's). Under its `Rules` it is at risk:
/// warning, or critical when far behind. A used-up window is critical whatever else is known. Otherwise nothing is said
/// about a window without a reset time, past its reset, or recorded more than `maxAge` ago. The headline speaks for the
/// weekly windows (the plan's and each model's): a reached one, else the worst at risk, else on track. The 5-hour window
/// colours its row only (running out is a short pause).
public struct UsagePace: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case onTrack, atRisk, reached }

    public struct Headline: Equatable, Sendable {
        public var kind: Kind
        public var text: String
        /// The symbol's colour: the speaking window's level.
        public var level: StatusBarModel.Level
    }

    /// When a window is at risk. A short one (a day or less) swings more and costs less to run out of.
    struct Rules: Equatable {
        /// Under this much used there is no colour: too little to tell.
        var floor: Double
        /// Warning under this headroom.
        var warning: Double
        /// Critical at or under this headroom.
        var critical: Double

        static let short = Rules(floor: 0.5, warning: 0.75, critical: 0.4)
        static let long = Rules(floor: 0.2, warning: 0.99, critical: 0.9)
        static let longestShortWindow: TimeInterval = 86400
        /// Absorbs float error, so a figure exactly on a threshold reads as written.
        static let epsilon = 1e-9
    }

    /// Figures older than this say nothing (refreshes are failing; usage elsewhere is unseen).
    static let maxAge: TimeInterval = 2 * 3600

    public var headline: Headline?
    var fiveHour: Verdict?
    var sevenDay: Verdict?
    /// One per `AccountUsage.modelWeekly` entry, in its order.
    var modelWeekly: [Verdict?] = []

    public static let none = UsagePace()

    private init() {}

    public init(_ usage: AccountUsage?, now: Date, locale: Locale, timeZone: TimeZone) {
        guard let usage else { return }
        // Each figure as of its own record time: a 5-hour/weekly record may keep an older per-model list.
        func verdict(_ window: UsageWindow?, fallback: TimeInterval, recordedAt: Date) -> Verdict? {
            window.flatMap { Self.verdict($0, fallbackLength: fallback, updatedAt: recordedAt, now: now) }
        }
        fiveHour = verdict(usage.fiveHour, fallback: StatusBarModel.fiveHourWindow, recordedAt: usage.updatedAt)
        sevenDay = verdict(usage.sevenDay, fallback: StatusBarModel.sevenDayWindow, recordedAt: usage.updatedAt)
        let models = (usage.modelWeekly ?? []).map {
            ($0.name, verdict($0.window, fallback: StatusBarModel.sevenDayWindow, recordedAt: usage.modelWeeklyRecordedAt))
        }
        modelWeekly = models.map(\.1)
        let weekly: [(name: String?, verdict: Verdict)] = ([(nil, sevenDay)] + models.map { ($0.0, $0.1) }).compactMap { name, verdict in
            verdict.map { (name, $0) }
        }
        headline = Self.headline(weekly, now: now, locale: locale, timeZone: timeZone)
    }

    // MARK: Verdicts

    enum Verdict: Equatable {
        case onTrack
        case atRisk(level: StatusBarModel.Level, headroom: Double, runsOut: Date, resetsAt: Date)
        case reached(resetsAt: Date?)

        var isAtRisk: Bool { if case .atRisk = self { true } else { false } }

        var level: StatusBarModel.Level {
            switch self {
            case .onTrack: .normal
            case .atRisk(let level, _, _, _): level
            case .reached: .critical
            }
        }
    }

    static func verdict(_ window: UsageWindow, fallbackLength: TimeInterval, updatedAt: Date, now: Date) -> Verdict? {
        if let resetsAt = window.resetsAt, resetsAt <= now { return nil }
        let used = min(1, max(0, window.utilization))
        // Used up says so whatever its age: only the pace needs a recent figure and a place in the window.
        if used >= 1 { return .reached(resetsAt: window.resetsAt) }
        guard let resetsAt = window.resetsAt, now.timeIntervalSince(updatedAt) <= maxAge else { return nil }
        let length = StatusBarModel.windowLength(window, fallback: fallbackLength)
        let start = resetsAt.addingTimeInterval(-length)
        let elapsed = updatedAt.timeIntervalSince(start)
        guard elapsed > 0, elapsed < length else { return nil }
        let rules = length <= Rules.longestShortWindow ? Rules.short : Rules.long
        let headroom = (1 - used) / (1 - elapsed / length)
        guard used >= rules.floor - Rules.epsilon, headroom < rules.warning - Rules.epsilon else { return .onTrack }
        // To the nearest minute: the shown time floors, and a float a hair short of the minute would read a minute early.
        let exact = start.addingTimeInterval(elapsed / used).timeIntervalSinceReferenceDate
        let runsOut = Date(timeIntervalSinceReferenceDate: (exact / 60).rounded() * 60)
        let level: StatusBarModel.Level = headroom <= rules.critical + Rules.epsilon ? .critical : .warning
        return .atRisk(level: level, headroom: headroom, runsOut: runsOut, resetsAt: resetsAt)
    }

    // MARK: Wording

    private static func headline(_ weekly: [(name: String?, verdict: Verdict)], now: Date, locale: Locale, timeZone: TimeZone) -> Headline? {
        func time(_ date: Date) -> String { LimitBannerModel.absolute(date, now: now, locale: locale, timeZone: timeZone) }
        for (name, verdict) in weekly {
            if case .reached(let resetsAt) = verdict {
                let limit = name.map { String(localized: "\($0) weekly limit reached.", bundle: #bundle) }
                    ?? String(localized: "Weekly limit reached.", bundle: #bundle)
                let text = resetsAt.map { "\(limit) \(String(localized: "Resets \(time($0)).", bundle: #bundle))" } ?? limit
                return Headline(kind: .reached, text: text, level: .critical)
            }
        }
        let atRisk = weekly.compactMap { name, verdict -> (name: String?, level: StatusBarModel.Level, runsOut: Date, resetsAt: Date)? in
            if case let .atRisk(level, _, runsOut, resetsAt) = verdict { (name, level, runsOut, resetsAt) } else { nil }
        }
        // Critical before warning, then the earliest to run out.
        let worst = atRisk.min {
            $0.level == $1.level ? $0.runsOut < $1.runsOut : $0.level == .critical
        }
        if let worst {
            let around = time(worst.runsOut)
            let early = earliness(worst.resetsAt.timeIntervalSince(worst.runsOut))
            let text = worst.name.map {
                String(localized: "At this pace you'll hit the \($0) weekly limit around \(around), \(early) before it resets.", bundle: #bundle)
            } ?? String(localized: "At this pace you'll hit the weekly limit around \(around), \(early) before it resets.", bundle: #bundle)
            return Headline(kind: .atRisk, text: text, level: worst.level)
        }
        guard !weekly.isEmpty else { return nil }
        return Headline(kind: .onTrack, text: String(localized: "On track: weekly usage is on pace.", bundle: #bundle), level: .normal)
    }

    /// "2 days", "1 day"; under a day "8 hr"; under an hour "25 min": the nearest minute, then the largest unit floored
    /// (at least 1 min).
    static func earliness(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded()))
        let days = minutes / 1440
        if days == 1 { return String(localized: "1 day", bundle: #bundle) }
        if days > 1 { return String(localized: "\(days) days", bundle: #bundle) }
        if minutes >= 60 { return String(localized: "\(minutes / 60) hr", bundle: #bundle) }
        return String(localized: "\(minutes) min", bundle: #bundle)
    }
}
