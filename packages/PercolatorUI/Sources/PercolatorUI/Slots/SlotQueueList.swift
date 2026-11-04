import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The machine-wide build/test queue: a budget meter per pool (`slots-pool-<name>`), then every job, running before
/// waiting per pool (the daemon's order), each a row `slots-row-<id>` with Run next (`slots-run-next-<id>`, waiting jobs
/// of a known session only) and Cancel (`slots-cancel-<id>`). A nil action hides its buttons (the menu bar helper has
/// no Cancel). Asking before stopping a running job is the host's (`onCancel` gets every job). Re-reads the clock
/// every 30 s for the ages.
public struct SlotQueueList: View {
    private let snapshot: SlotSnapshot
    private let onRunNext: ((SlotJob) -> Void)?
    private let onCancel: ((SlotJob) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(snapshot: SlotSnapshot, onRunNext: ((SlotJob) -> Void)?, onCancel: ((SlotJob) -> Void)?) {
        self.snapshot = snapshot
        self.onRunNext = onRunNext
        self.onCancel = onCancel
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(now: context.date)
        }
    }

    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Grid(alignment: .leading, horizontalSpacing: Spacing.m, verticalSpacing: Spacing.m) {
                ForEach(snapshot.pools, id: \.name) { pool in
                    meter(SlotPoolPresentation(pool: pool))
                }
            }
            if !snapshot.pools.isEmpty, !snapshot.jobs.isEmpty { Divider() }
            ForEach(snapshot.jobs) { job in
                row(job, SlotJobPresentation(job: job, now: now))
                    .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: snapshot.jobs.map(\.id))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: snapshot.pools.map(\.name))
    }

    /// One `GridRow` per pool: name | bar | "used of budget", so every pool's bar has the same x and width.
    private func meter(_ pool: SlotPoolPresentation) -> some View {
        GridRow {
            Text(verbatim: pool.displayTitle).font(.caption.weight(.semibold)).lineLimit(1)
                .footerAnchor("slots-pool-\(pool.title)", .label)
            ProgressView(value: pool.fraction)
                .progressViewStyle(.linear)
                .controlSize(.small)
                .gridColumnAlignment(.leading)
                .frame(maxWidth: .infinity)
                .footerAnchor("slots-pool-\(pool.title)", .bar)
            Text(verbatim: pool.text).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                .gridColumnAlignment(.trailing)
                .footerAnchor("slots-pool-\(pool.title)", .percent)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: pool.accessibilityLabel))
        .accessibilityIdentifier("slots-pool-\(pool.title)")
    }

    private func row(_ job: SlotJob, _ presentation: SlotJobPresentation) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: presentation.isRunning ? "hammer" : "hourglass")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Spacing.s) {
                    Text(verbatim: presentation.title).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: presentation.poolTag)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Spacing.s)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
                Text(verbatim: presentation.detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Spacing.s)
            if let onRunNext, !presentation.isRunning {
                Button(String(localized: "Run Next", bundle: #bundle), systemImage: "arrow.up.to.line") { onRunNext(job) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(!presentation.canRunNext)
                    .help(presentation.canRunNext
                        ? Text("Run this session's jobs next", bundle: #bundle)
                        : Text("No session uses this folder", bundle: #bundle))
                    .accessibilityIdentifier("slots-run-next-\(presentation.id)")
            }
            if let onCancel {
                Button(String(localized: "Cancel Job", bundle: #bundle), systemImage: "xmark.circle") { onCancel(job) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(presentation.isRunning
                        ? Text("Stop this job", bundle: #bundle)
                        : Text("Remove this job from the queue", bundle: #bundle))
                    .accessibilityIdentifier("slots-cancel-\(presentation.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        .accessibilityIdentifier("slots-row-\(presentation.id)")
    }
}
