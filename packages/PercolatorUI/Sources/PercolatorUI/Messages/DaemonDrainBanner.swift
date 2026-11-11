import PercolatorProtocol
import SwiftUI

/// The daemon waits for its agents to go idle before it restarts or quits (#494): what it waits for, with Restart Now
/// and, when given, Cancel Restart. Shared by every client; wording in `DaemonDrainMessage`.
public struct DaemonDrainBanner: View {
    let drain: DaemonDrain
    let sessions: [SessionID: Session]
    let onStopNow: () -> Void
    /// Nil hides Cancel (a mismatched daemon can't be told to cancel).
    let onCancel: (() -> Void)?

    public init(drain: DaemonDrain, sessions: [SessionID: Session], onStopNow: @escaping () -> Void, onCancel: (() -> Void)?) {
        self.drain = drain
        self.sessions = sessions
        self.onStopNow = onStopNow
        self.onCancel = onCancel
    }

    public var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(DaemonDrainMessage.summary(drain))
                    .accessibilityIdentifier("daemon-drain-summary")
                ForEach(Array(DaemonDrainMessage.lines(drain, sessions: sessions).enumerated()), id: \.offset) { _, line in
                    Text(line).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: Spacing.m)
            if !drain.isIdle {
                if let onCancel {
                    Button(DaemonDrainMessage.cancelTitle, action: onCancel)
                        .accessibilityIdentifier("daemon-drain-cancel")
                }
                Button(DaemonDrainMessage.nowTitle(drain), role: .destructive, action: onStopNow)
                    .help(String(localized: "Stop now: running turns and background tasks end, and agents continue them after the restart.", bundle: #bundle))
                    .accessibilityIdentifier("daemon-drain-now")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("daemon-drain-banner")
    }
}
