import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The sidebar footer's build queue card: a summary line ("Build queue" … "1 running · 2 waiting") that expands in
/// place to the `SlotQueueList`, its waiting jobs folded past two (`SlotQueueSections`) so the card's height stays
/// bounded. Draws nothing while the daemon reports no pools.
public struct BuildQueueCard: View {
    private let snapshot: SlotSnapshot
    private let sessionName: (SessionID) -> String?
    private let onRunNext: (SlotJob) -> Void
    private let onCancel: (SlotJob) -> Void
    private let onOpen: ((SlotJob) -> Void)?
    private let onOpenSettings: (() -> Void)?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `onOpenSettings` adds a "Slot settings…" link under the expanded list; `sessionName` titles the rows; `onOpen`
    /// opens a clicked job's window.
    public init(
        snapshot: SlotSnapshot, sessionName: @escaping (SessionID) -> String?, onRunNext: @escaping (SlotJob) -> Void, onCancel: @escaping (SlotJob) -> Void,
        onOpen: ((SlotJob) -> Void)? = nil, onOpenSettings: (() -> Void)? = nil
    ) {
        self.onOpen = onOpen
        self.snapshot = snapshot
        self.sessionName = sessionName
        self.onRunNext = onRunNext
        self.onCancel = onCancel
        self.onOpenSettings = onOpenSettings
    }

    /// The card shows once there is a pool to meter.
    public nonisolated static func isVisible(_ snapshot: SlotSnapshot) -> Bool { !snapshot.pools.isEmpty }

    /// The summary's right-hand text.
    static func summaryText(for snapshot: SlotSnapshot) -> String {
        SlotQueueSummary(snapshot: snapshot).line ?? String(localized: "Idle", bundle: #bundle)
    }

    public var body: some View {
        card.animation(Motion.toggle(reduceMotion: reduceMotion), value: Self.isVisible(snapshot))
    }

    @ViewBuilder private var card: some View {
        if Self.isVisible(snapshot) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                Button {
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { expanded.toggle() }
                } label: {
                    HStack(spacing: SidebarFooterMetrics.columnSpacing) {
                        Image(systemName: "hammer")
                            .foregroundStyle(.secondary)
                            .frame(width: SidebarFooterMetrics.markWidth)
                        Text("Build queue", bundle: #bundle).fontWeight(.medium)
                        Spacer(minLength: Spacing.s)
                        Text(verbatim: Self.summaryText(for: snapshot)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                    .font(.caption)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(Text(expanded ? "Expanded" : "Collapsed", bundle: #bundle))
                .accessibilityIdentifier("footer-queue")
                if expanded {
                    SlotQueueList(
                        snapshot: snapshot, sessionName: sessionName, onRunNext: onRunNext, onCancel: onCancel, onOpen: onOpen, summarizesWaiting: true)
                        .transition(.opacity)
                    if let onOpenSettings {
                        Button(action: onOpenSettings) {
                            Text("Slot settings…", bundle: #bundle).font(.caption)
                        }
                        .linkButtonStyle()
                        .accessibilityIdentifier("build-queue-settings")
                        .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FooterCardStyle.fill, in: RoundedRectangle(cornerRadius: FooterCardStyle.cornerRadius))
            .transition(.opacity)
        }
    }
}
