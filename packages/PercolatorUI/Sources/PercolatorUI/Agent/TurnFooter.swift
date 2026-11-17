import PercolatorClient
import PercolatorProtocol
import SwiftUI

enum TurnFooterText {
    /// `limit` is set only for the turn that hit the usage limit still in force (`TranscriptBuilder`): a wait, said
    /// plainly instead of Claude's raw error text.
    static func text(for result: TurnResult, limit: AgentLimit? = nil, showsCost: Bool = true) -> String {
        if limit != nil { return String(localized: "Limit reached", bundle: #bundle) }
        if result.isError {
            // Claude reports a user interrupt as an execution error, Codex as an `interrupted` turn.
            return ["error_during_execution", "interrupted"].contains(result.subtype)
                ? String(localized: "Interrupted", bundle: #bundle)
                : (result.text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                    ?? String(localized: "Failed", bundle: #bundle))
        }
        var parts: [String] = []
        if let ms = result.durationMs { parts.append(String(format: "%.1fs", Double(ms) / 1000)) }
        if showsCost, let cost = result.costUSD { parts.append(String(format: "$%.2f", cost)) }
        return parts.isEmpty ? String(localized: "Done", bundle: #bundle) : parts.joined(separator: " · ")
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
    var limit: AgentLimit?
    @Environment(\.providerInfo) private var provider

    var body: some View {
        HStack(spacing: Spacing.s) {
            if limit != nil {
                // A wait, not a failure: the status language's clock in the waiting tone.
                Image(systemName: "clock.fill").foregroundStyle(.statusWaiting).accessibilityHidden(true)
            } else if result.isError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError).accessibilityHidden(true)
            }
            Text(verbatim: TurnFooterText.text(for: result, limit: limit, showsCost: ProviderInfo.showsCost(provider)))
                .monospacedDigit().foregroundStyle(style)
        }
        .font(TranscriptType.metadata)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var style: AnyShapeStyle {
        if limit != nil { return AnyShapeStyle(.secondary) }
        return result.isError ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(.secondary)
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
