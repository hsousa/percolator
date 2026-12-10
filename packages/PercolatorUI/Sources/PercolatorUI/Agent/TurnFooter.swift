import PercolatorClient
import PercolatorProtocol
import SwiftUI

enum TurnFooterText {
    /// A successful turn shows a footer only when it ran at least this long, seconds.
    static let minimumSuccessSeconds = 30.0

    /// Whether a turn gets a footer row: failures, interrupts and past limits always; a success only when it ran
    /// `minimumSuccessSeconds` or more (no duration: not known to be long, so no row). A turn the limit banner speaks
    /// for gets none (`TranscriptBuilder`).
    static func isShown(_ result: TurnResult) -> Bool {
        if result.hitLimit == true || result.isError { return true }
        guard let ms = result.durationMs else { return false }
        return Double(ms) / 1000 >= minimumSuccessSeconds
    }

    /// Failed turns read in the error tone; a turn that hit a usage limit (#1079) was a wait, not a failure.
    static func isErrorTone(_ result: TurnResult) -> Bool {
        result.isError && result.hitLimit != true
    }

    /// Claude reports a user interrupt as an execution error, Codex as an `interrupted` turn.
    static func isInterrupt(_ result: TurnResult) -> Bool {
        ["error_during_execution", "interrupted"].contains(result.subtype)
    }

    /// `Worked for 4m 12s · 9:47 · $0.03`: the clock time (with the date when `at` isn't today) only when known.
    /// A turn that hit a usage limit (only shown once it cleared) says "Limit reset", never the provider's raw text.
    static func text(for result: TurnResult, showsCost: Bool = true, at: Date? = nil,
                     now: Date = .now, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        if result.hitLimit == true { return String(localized: "Limit reset", bundle: #bundle) }
        if result.isError {
            return isInterrupt(result)
                ? String(localized: "Interrupted", bundle: #bundle)
                : (result.text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                    ?? String(localized: "Failed", bundle: #bundle))
        }
        var parts: [String] = []
        if let ms = result.durationMs {
            parts.append(String(localized: "Worked for \(duration(seconds: ms / 1000))", bundle: #bundle))
        }
        if let at { parts.append(clock(at, now: now, locale: locale, timeZone: timeZone)) }
        if showsCost, let cost = result.costUSD { parts.append(String(format: "$%.2f", cost)) }
        return parts.isEmpty ? String(localized: "Done", bundle: #bundle) : parts.joined(separator: " · ")
    }

    /// `45s`, `4m 12s`, `1h 2m`.
    static func duration(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
    }

    private static func clock(_ at: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var style: Date.FormatStyle = .dateTime.locale(locale)
        style.timeZone = timeZone
        let time = at.formatted(style.hour().minute())
        if calendar.isDate(at, inSameDayAs: now) { return time }
        return at.formatted(style.month(.abbreviated).day()) + " " + time
    }
}

/// What an exit row says (`ExitRow`, the drawn one): the process's exit or the daemon's record of an abnormal end.
enum ExitRowText {
    /// The exit message shows at most this many lines.
    static let messageLineLimit = 6

    static func title(_ exit: ProcessExit) -> String {
        exit.signaled
            ? String(localized: "Agent stopped (signal \(exit.status))", bundle: #bundle)
            : String(localized: "Agent exited (status \(exit.status))", bundle: #bundle)
    }

    static func title(_ exit: AgentExit) -> String {
        switch exit.reason {
        case .crashed: String(localized: "Agent stopped unexpectedly", bundle: #bundle)
        case .launchFailed: String(localized: "Agent couldn't start", bundle: #bundle)
        case .daemonRestart: String(localized: "Turn interrupted by a daemon restart", bundle: #bundle)
        }
    }
}

/// The quiet line that ends a turn.
struct TurnFooter: View {
    let result: TurnResult
    var at: Date?
    @Environment(\.providerInfo) private var provider

    var body: some View {
        HStack(spacing: Spacing.s) {
            if TurnFooterText.isErrorTone(result) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError).accessibilityHidden(true)
            }
            Text(verbatim: TurnFooterText.text(for: result, showsCost: ProviderInfo.showsCost(provider), at: at))
                .monospacedDigit().foregroundStyle(style)
        }
        .font(TranscriptType.metadata)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var style: AnyShapeStyle {
        TurnFooterText.isErrorTone(result) ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(.secondary)
    }
}

/// An agent process that died, or a turn the daemon recorded as ended abnormally (`AgentExit`): what happened and an
/// optional Retry that resends the last prompt.
struct ExitRow: View {
    let title: String
    let message: String?
    let retry: (() -> Void)?

    init(exit: ProcessExit, retry: (() -> Void)?) {
        title = ExitRowText.title(exit)
        message = exit.message
        self.retry = retry
    }

    init(exit: AgentExit, retry: (() -> Void)?) {
        title = ExitRowText.title(exit)
        message = exit.message
        self.retry = retry
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: title).font(.callout)
                if let message, !message.isEmpty {
                    Text(verbatim: message).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(ExitRowText.messageLineLimit)
                }
            }
            Spacer()
            if let retry { Button(action: retry) { Text("Retry", bundle: .module) }.accessibilityIdentifier("agent-retry") }
        }
    }
}
