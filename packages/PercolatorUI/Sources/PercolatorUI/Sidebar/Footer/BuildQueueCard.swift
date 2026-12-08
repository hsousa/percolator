import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The sidebar footer's build queue card: a summary line ("Build queue" … "1 running · 2 waiting") that expands in
/// place to the `SlotQueueList`: gating pools' meters, then every row (`entries`, a just-finished job lingering) in one
/// list that scrolls past `SlotQueueListMetrics.listMaxHeight`. A row's click opens `detail` in a popover anchored to it
/// (#746). Booted simulators (`simulators`, ADR 0044) list under the jobs. Draws nothing while the daemon reports no
/// pools and no booted simulator.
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
    private let simulators: SlotSimulatorSection?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `sessionName` titles the rows, `projectTile` gives each its project's tile; `onDetailShown`/`onDetailHidden` report the job whose popover shows.
    public init(
        snapshot: SlotSnapshot, entries: [SlotQueueEntry], sessionName: @escaping (SessionID) -> String?,
        projectTile: @escaping (SlotJob) -> SlotProjectTile, onRunNext: @escaping (SlotJob) -> Void,
        onCancel: @escaping (SlotJob) -> Void, detail: ((SlotJob) -> AnyView)? = nil,
        onDetailShown: @escaping (String) -> Void = { _ in }, onDetailHidden: @escaping (String) -> Void = { _ in },
        simulators: SlotSimulatorSection? = nil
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
        self.simulators = simulators
    }

    /// Past this the card's rows scroll (the menu bar popover uses it too).
    public nonisolated static var listMaxHeight: CGFloat { SlotQueueListMetrics.listMaxHeight }

    /// The card shows once there is a pool to meter or a simulator is booted.
    public nonisolated static func isVisible(_ snapshot: SlotSnapshot) -> Bool {
        !snapshot.pools.isEmpty || snapshot.simulators?.isEmpty == false
    }

    /// The summary's right-hand text: the queue's counts, else how many just-finished jobs failed (a collapsed card
    /// still tells), else Idle; then `· N sims` while any is booted. Also the iOS Build Queue sheet's header (#708).
    public static func summaryText(for snapshot: SlotSnapshot, entries: [SlotQueueEntry] = []) -> String {
        let queue = queueText(for: snapshot, entries: entries)
        guard let booted = snapshot.simulators?.count, booted > 0 else { return queue }
        return "\(queue) · \(SlotSimulatorList.countText(booted))"
    }

    private static func queueText(for snapshot: SlotSnapshot, entries: [SlotQueueEntry]) -> String {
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
            .simulators(simulators)
    }
}
