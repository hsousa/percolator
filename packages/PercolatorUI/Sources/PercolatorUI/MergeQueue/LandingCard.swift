import Foundation
import PercolatorProtocol

/// What the transcript says about work that landed or came back from the merge queue (#1607): `LandingCardLayout` draws it,
/// `LandingCardView` is its SwiftUI twin. Pure.
struct LandingCard: Equatable {
    /// Commit titles on the card; "and N more commits" stands for the rest.
    static let maxTitles = 3

    enum Kind: String, Equatable { case landed, returned, after }

    struct Line: Equatable {
        enum Role: Equatable { case main, detail }
        let text: String
        var role: Role = .main
    }

    let kind: Kind
    let title: String
    /// Short.
    let commit: String
    let lines: [Line]
    /// Nothing ran (the person said no): there is nothing more to show.
    let hasDetails: Bool

    /// Nil: a state this version has no card for; the notice's text says it.
    init?(_ landing: LandingSummary) {
        commit = LandingWords.short(landing.commit)
        hasDetails = !landing.steps.isEmpty
        if let notice = landing.notice {
            kind = .after
            title = String(localized: "After landing", bundle: #bundle)
            lines = [Line(text: notice), Line(text: String(localized: "The work stays landed.", bundle: #bundle), role: .detail)]
            return
        }
        switch landing.state {
        case .landed:
            kind = .landed
            title = landing.branch.map { String(localized: "Landed on \($0)", bundle: #bundle) } ?? String(localized: "Landed", bundle: #bundle)
            lines = Self.commits(landing) + [Self.times(landing)].compactMap(\.self)
        case .returned:
            kind = .returned
            title = String(localized: "Came back from the merge queue", bundle: #bundle)
            lines = Self.reason(landing) + [Line(text: Self.checked(landing), role: .detail)]
        case .waiting, .rebasing, .verifying, .pushing, .removed, nil: return nil
        }
    }

    /// Whether `landing`'s card offers Archive Session while it is the conversation's latest (#1632): work that came back isn't
    /// done. Nil: it has no card.
    static func offersArchive(_ landing: LandingSummary) -> Bool? {
        if landing.notice != nil { return true }
        return switch landing.state {
        case .landed: true
        case .returned: false
        case .waiting, .rebasing, .verifying, .pushing, .removed, nil: nil
        }
    }

    var symbol: String {
        switch kind {
        case .landed: LandingGlyph.symbol
        case .returned: "arrow.uturn.backward"
        case .after: "exclamationmark.triangle.fill"
        }
    }

    var tint: SymbolSlot.Tint { kind == .landed ? .success : .waiting }

    /// Everything but the button, for VoiceOver.
    var accessibilityLabel: String { ([title, commit] + lines.map(\.text)).filter { !$0.isEmpty }.joined(separator: ", ") }

    private static func commits(_ landing: LandingSummary) -> [Line] {
        let titles = landing.commits.prefix(maxTitles).map { Line(text: $0.title) }
        let more = landing.commitCount - titles.count
        guard !titles.isEmpty, more > 0 else { return titles }
        return titles + [Line(text: LandingWords.more(more), role: .detail)]
    }

    /// "Waited 4 min · checked in 19 min · 7 builds".
    private static func times(_ landing: LandingSummary) -> Line? {
        var parts: [String] = []
        // A wait under a minute is no wait.
        if let wait = landing.waitSeconds, wait >= 60 { parts.append(String(localized: "Waited \(LandingWords.duration(wait))", bundle: #bundle)) }
        if let checks = landing.step(.checks) {
            if checks.state == .skipped {
                parts.append(LandingWords.skipped(checks.skip))
            } else if let seconds = checks.seconds {
                parts.append(String(localized: "checked in \(LandingWords.duration(seconds))", bundle: #bundle))
            }
        }
        if landing.buildCount > 0 { parts.append(LandingWords.builds(landing.buildCount)) }
        guard let first = parts.first else { return nil }
        parts[0] = first.prefix(1).localizedUppercase + first.dropFirst()
        return Line(text: parts.joined(separator: " · "), role: .detail)
    }

    private static func reason(_ landing: LandingSummary) -> [Line] {
        let message = landing.failure?.message ?? ""
        let build = landing.failedBuild.map { build in
            build.seconds.map { String(localized: "Last build that failed: \(build.label), after \(LandingWords.duration($0))", bundle: #bundle) }
                ?? String(localized: "Last build that failed: \(build.label)", bundle: #bundle)
        }
        return [message.isEmpty ? nil : message, build].compactMap(\.self).map { Line(text: $0) }
    }

    /// "2 commits · checked on main at d9ed65b44".
    private static func checked(_ landing: LandingSummary) -> String {
        let checks = landing.step(.checks)
        let what: String = if let checks, checks.state == .skipped, checks.skip != .noChecks {
            LandingWords.skipped(checks.skip)
        } else if checks == nil || checks?.state == .skipped {
            String(localized: "nothing was checked", bundle: #bundle)
        } else if let branch = landing.branch, let base = landing.base {
            String(localized: "checked on \(branch) at \(LandingWords.short(base))", bundle: #bundle)
        } else {
            String(localized: "checked", bundle: #bundle)
        }
        return [landing.commitCount > 0 ? LandingWords.commits(landing.commitCount) : nil, what].compactMap(\.self).joined(separator: " · ")
    }
}
