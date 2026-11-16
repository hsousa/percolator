import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The sidebar footer's build queue card: a summary line ("Build queue" … "1 running · 2 waiting") that expands in
/// place to the `SlotQueueList`: gating pools' meters, then every row (`entries`, a just-finished job lingering) in one
/// list that scrolls past `SlotQueueListMetrics.listMaxHeight`. A row's click opens `detail` in a popover anchored to it
/// (#746). Draws nothing while the daemon reports no pools.
public struct BuildQueueCard: View {
    private let snapshot: SlotSnapshot
    private let entries: [SlotQueueEntry]
    private let sessionName: (SessionID) -> String?
    private let projectTile: (SlotJob) -> SlotProjectTile
    private let onRunNext: (SlotJob) -> Void
    private let onCancel: (SlotJob) -> Void
    private let detail: ((SlotJob) -> AnyView)?
    private let onDetailShown: (String) -> Void
    private let onDetailHidden: (String) -> Void
    private let onOpenSettings: (() -> Void)?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `onOpenSettings` adds a "Slot settings…" link under the expanded list; `sessionName` titles the rows,
    /// `projectTile` gives each its project's tile; `onDetailShown`/`onDetailHidden` report the job whose popover shows.
    public init(
        snapshot: SlotSnapshot, entries: [SlotQueueEntry], sessionName: @escaping (SessionID) -> String?,
        projectTile: @escaping (SlotJob) -> SlotProjectTile, onRunNext: @escaping (SlotJob) -> Void,
        onCancel: @escaping (SlotJob) -> Void, detail: ((SlotJob) -> AnyView)? = nil,
        onDetailShown: @escaping (String) -> Void = { _ in }, onDetailHidden: @escaping (String) -> Void = { _ in },
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.entries = entries
        self.sessionName = sessionName
        self.projectTile = projectTile
        self.onRunNext = onRunNext
        self.onCancel = onCancel
        self.detail = detail
        self.onDetailShown = onDetailShown
        self.onDetailHidden = onDetailHidden
        self.onOpenSettings = onOpenSettings
    }

    /// The card shows once there is a pool to meter.
    public nonisolated static func isVisible(_ snapshot: SlotSnapshot) -> Bool { !snapshot.pools.isEmpty }

    /// The summary's right-hand text: the queue's counts, else how many just-finished jobs failed (a collapsed card
    /// still tells), else Idle.
    static func summaryText(for snapshot: SlotSnapshot, entries: [SlotQueueEntry] = []) -> String {
        if let line = SlotQueueSummary(snapshot: snapshot).line { return line }
        let failed = entries.count { if case .exit(let code?) = $0.finish { code != 0 } else { false } }
        return failed > 0 ? String(localized: "\(failed) failed", bundle: #bundle) : String(localized: "Idle", bundle: #bundle)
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
                        Text(verbatim: Self.summaryText(for: snapshot, entries: entries)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                    .font(.caption)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(Text(expanded ? "Expanded" : "Collapsed", bundle: #bundle))
                .accessibilityIdentifier("footer-queue")
                if expanded {
                    list.transition(.opacity)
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

    private var list: some View {
        SlotQueueList(
            pools: snapshot.pools, entries: entries, sessionName: sessionName, projectTile: projectTile, onRunNext: onRunNext,
            onCancel: onCancel, maxListHeight: SlotQueueListMetrics.listMaxHeight, onDetailShown: onDetailShown,
            onDetailHidden: onDetailHidden, detail: detail)
    }
}
