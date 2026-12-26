import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The sidebar footer's compact build queue card (`footer-queue`, #1378): the counts (`BuildQueueFace`), then up to two
/// running jobs and how many more run. One to four lines, so it never scrolls. A click opens `popover` beside it (the
/// whole queue). Draws nothing while the daemon reports no pools and no booted simulator.
public struct BuildQueueCard<Popover: View>: View {
    private let snapshot: SlotSnapshot
    private let entries: [SlotQueueEntry]
    private let sessionName: (SessionID) -> String?
    private let projectTile: (SlotJob) -> SlotProjectTile
    @Binding private var presentation: BuildQueuePresentation
    private let popover: () -> Popover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `sessionName` titles the running jobs, `projectTile` gives each its project's tile.
    public init(
        snapshot: SlotSnapshot, entries: [SlotQueueEntry], sessionName: @escaping (SessionID) -> String?,
        projectTile: @escaping (SlotJob) -> SlotProjectTile, presentation: Binding<BuildQueuePresentation>,
        @ViewBuilder popover: @escaping () -> Popover
    ) {
        self.snapshot = snapshot
        self.entries = entries
        self.sessionName = sessionName
        self.projectTile = projectTile
        _presentation = presentation
        self.popover = popover
    }

    public var body: some View {
        card.animation(Motion.toggle(reduceMotion: reduceMotion), value: BuildQueueSummary.isVisible(snapshot))
    }

    @ViewBuilder private var card: some View {
        if BuildQueueSummary.isVisible(snapshot) {
            let face = BuildQueueFace(snapshot: snapshot, entries: entries)
            Button { presentation.toggle(at: .now) } label: { label(face) }
                .buttonStyle(.plain)
                .help(Text(verbatim: face.spoken))
                .accessibilityLabel(Text("Build queue, \(face.spoken)", bundle: #bundle))
                .accessibilityValue(Text(verbatim: BuildQueueSummary.text(for: snapshot, entries: entries)))
                .accessibilityIdentifier("footer-queue")
                .popover(isPresented: isOpen, opening: .trailing) { popover() }
                .transition(.opacity)
        }
    }

    private var isOpen: Binding<Bool> {
        Binding(get: { presentation.isOpen }, set: { if $0 { presentation.open() } else { presentation.dismissed(at: .now) } })
    }

    private func label(_ face: BuildQueueFace) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                Text("Build queue", bundle: #bundle).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: Spacing.s)
                if face.isIdle {
                    Text("Idle", bundle: #bundle).foregroundStyle(.secondary)
                } else {
                    ForEach(face.counts) { count($0) }
                }
            }
            if !face.rows.isEmpty {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        ForEach(face.rows) { row($0, now: context.date) }
                    }
                }
            }
            if let more = face.moreText { Text(verbatim: more).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
        }
        .font(.caption)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FooterCardStyle.fill, in: RoundedRectangle(cornerRadius: FooterCardStyle.cornerRadius))
        .contentShape(Rectangle())
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: face)
    }

    private func count(_ count: BuildQueueFace.Count) -> some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: count.symbol)
            Text(verbatim: "\(count.value)").monospacedDigit()
        }
        .foregroundStyle(count.kind == .failed || count.kind == .highCPU ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(.secondary))
        .fixedSize()
    }

    /// A running job on one line: tile, name, age.
    private func row(_ job: SlotJob, now: Date) -> some View {
        let presentation = SlotJobPresentation(job: job, sessionName: job.namingSessionID.flatMap(sessionName), now: now)
        let tile = projectTile(job)
        return HStack(spacing: Spacing.s) {
            ProjectTile(icon: tile.icon, tint: tile.tint, image: tile.image)
                .environment(\.sidebarGeometry, .macTile(side: SidebarFooterMetrics.markWidth))
            Text(verbatim: presentation.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: Spacing.s)
            Text(verbatim: presentation.elapsed).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }
}

/// The queue in words, and whether there is one to show: the card, the iOS sheet (#708) and the menu bar helper. Pure.
public enum BuildQueueSummary {
    /// Past this the queue's rows scroll (the footer's popover and the menu bar helper).
    public static var listMaxHeight: CGFloat { SlotQueueListMetrics.listMaxHeight }

    /// The queue shows once there is a pool to meter or a simulator is booted.
    public static func isVisible(_ snapshot: SlotSnapshot) -> Bool {
        !snapshot.pools.isEmpty || snapshot.simulators?.isEmpty == false
    }

    /// The queue's counts, else how many just-finished jobs failed, else Idle; then `· N sims` while any is booted.
    public static func text(for snapshot: SlotSnapshot, entries: [SlotQueueEntry] = []) -> String {
        let queue = queueText(for: snapshot, entries: entries)
        guard let booted = snapshot.simulators?.count, booted > 0 else { return queue }
        return "\(queue) · \(SlotSimulatorList.countText(booted))"
    }

    private static func queueText(for snapshot: SlotSnapshot, entries: [SlotQueueEntry]) -> String {
        if let line = SlotQueueSummary(snapshot: snapshot).line { return line }
        let failed = BuildQueueFace.failures(in: entries)
        return failed > 0 ? String(localized: "\(failed) failed", bundle: #bundle) : String(localized: "Idle", bundle: #bundle)
    }
}
