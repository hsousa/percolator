import Foundation
import PercolatorProtocol

/// Whether an account's usage is on track to last its windows (#826): the usage popovers' headline and row hints. Pure.
///
/// A window's pace is a straight line from its start through its figure as recorded (`AccountUsage.updatedAt`, the
/// per-model ones `modelWeeklyRecordedAt`; not now: the figure is that moment's); it runs out where the line reaches
/// 100%, at risk when that is before its reset. A used-up window is reached whenever. Otherwise nothing is said about a
/// window without a reset time, past its reset, or under `minElapsed` into it, nor about figures older than `maxAge`. The headline speaks for the weekly windows (the plan's and each model's): a reached one, else
/// the earliest to run out, else on track. The 5-hour window gets a row hint only (running out is a short pause).
public struct UsagePace: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case onTrack, atRisk, reached }

    public struct Headline: Equatable, Sendable {
        public var kind: Kind
        public var text: String
        /// The symbol's colour: normal on track, warning at risk, critical reached.
        public var level: StatusBarModel.Level
    }

    /// Too early in a window to tell below this fraction of it.
    static let minElapsed = 0.10
    /// Figures older than this say nothing (refreshes are failing; usage elsewhere is unseen).
    static let maxAge: TimeInterval = 2 * 3600

    public var headline: Headline?
    public var fiveHourAtRisk = false
    public var sevenDayAtRisk = false
    /// One per `AccountUsage.modelWeekly` entry, in its order.
    public var modelWeeklyAtRisk: [Bool] = []

    public static let none = UsagePace()

    private init() {}

    public init(_ usage: AccountUsage?, now: Date, locale: Locale, timeZone: TimeZone) {
        guard let usage else { return }
        // Each figure as of its own record time: a 5-hour/weekly record may keep an older per-model list.
        func verdict(_ window: UsageWindow?, fallback: TimeInterval, recordedAt: Date) -> Verdict? {
            guard now.timeIntervalSince(recordedAt) <= Self.maxAge else { return nil }
            return window.flatMap { Self.verdict($0, fallbackLength: fallback, updatedAt: recordedAt, now: now) }
        }
        fiveHourAtRisk = verdict(usage.fiveHour, fallback: StatusBarModel.fiveHourWindow, recordedAt: usage.updatedAt)?.isAtRisk ?? false
        let sevenDay = verdict(usage.sevenDay, fallback: StatusBarModel.sevenDayWindow, recordedAt: usage.updatedAt)
        sevenDayAtRisk = sevenDay?.isAtRisk ?? false
        let models = (usage.modelWeekly ?? []).map {
            ($0.name, verdict($0.window, fallback: StatusBarModel.sevenDayWindow, recordedAt: usage.modelWeeklyRecordedAt))
        }
        modelWeeklyAtRisk = models.map { $0.1?.isAtRisk ?? false }
        let weekly: [(name: String?, verdict: Verdict)] = ([(nil, sevenDay)] + models.map { ($0.0, $0.1) }).compactMap { name, verdict in
            verdict.map { (name, $0) }
        }
        headline = Self.headline(weekly, now: now, locale: locale, timeZone: timeZone)
    }

    // MARK: Verdicts

    enum Verdict: Equatable {
        case onTrack
        case atRisk(runsOut: Date, resetsAt: Date)
        case reached(resetsAt: Date)

        var isAtRisk: Bool { if case .atRisk = self { true } else { false } }
    }

    static func verdict(_ window: UsageWindow, fallbackLength: TimeInterval, updatedAt: Date, now: Date) -> Verdict? {
        guard let resetsAt = window.resetsAt, resetsAt > now else { return nil }
        let used = min(1, max(0, window.utilization))
        // Used up says so however early: only the projection needs time in the window.
        if used >= 1 { return .reached(resetsAt: resetsAt) }
        let length = StatusBarModel.windowLength(window, fallback: fallbackLength)
        let start = resetsAt.addingTimeInterval(-length)
        let elapsed = updatedAt.timeIntervalSince(start)
        guard elapsed >= length * minElapsed, elapsed <= length else { return nil }
        guard used > 0 else { return .onTrack }
        // To the nearest minute: the shown time floors, and a float a hair short of the minute would read a minute early.
        let exact = start.addingTimeInterval(elapsed / used).timeIntervalSinceReferenceDate
        let runsOut = Date(timeIntervalSinceReferenceDate: (exact / 60).rounded() * 60)
        return runsOut < resetsAt ? .atRisk(runsOut: runsOut, resetsAt: resetsAt) : .onTrack
    }

    // MARK: Wording

    private static func headline(_ weekly: [(name: String?, verdict: Verdict)], now: Date, locale: Locale, timeZone: TimeZone) -> Headline? {
        func time(_ date: Date) -> String { LimitBannerModel.absolute(date, now: now, locale: locale, timeZone: timeZone) }
        for (name, verdict) in weekly {
            if case .reached(let resetsAt) = verdict {
                let text = name.map { String(localized: "\($0) weekly limit reached. Resets \(time(resetsAt)).", bundle: #bundle) }
                    ?? String(localized: "Weekly limit reached. Resets \(time(resetsAt)).", bundle: #bundle)
                return Headline(kind: .reached, text: text, level: .critical)
            }
        }
        let atRisk = weekly.compactMap { name, verdict -> (name: String?, runsOut: Date, resetsAt: Date)? in
            if case let .atRisk(runsOut, resetsAt) = verdict { (name, runsOut, resetsAt) } else { nil }
        }
        if let worst = atRisk.min(by: { $0.runsOut < $1.runsOut }) {
            let around = time(worst.runsOut)
            let early = earliness(worst.resetsAt.timeIntervalSince(worst.runsOut))
            let text = worst.name.map {
                String(localized: "At this pace you'll hit the \($0) weekly limit around \(around), \(early) before it resets.", bundle: #bundle)
            } ?? String(localized: "At this pace you'll hit the weekly limit around \(around), \(early) before it resets.", bundle: #bundle)
            return Headline(kind: .atRisk, text: text, level: .warning)
        }
        guard !weekly.isEmpty else { return nil }
        return Headline(kind: .onTrack, text: String(localized: "On track: weekly usage is below pace.", bundle: #bundle), level: .normal)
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
