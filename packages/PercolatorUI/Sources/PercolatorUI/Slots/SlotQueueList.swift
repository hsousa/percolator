import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The machine-wide build/test queue: a budget meter per pool (`slots-pool-<name>`), then every job, running before
/// waiting per pool (the daemon's order), each a row `slots-row-<id>` (`SlotQueueRow`) with Run next
/// (`slots-run-next-<id>`, waiting jobs only, enabled for a known session) and Cancel (`slots-cancel-<id>`), present in
/// the accessibility tree only while revealed (hover/focus). A nil action hides its buttons (the menu bar helper has no
/// Cancel). Asking before stopping a running job is the host's (`onCancel` gets every job). Re-reads the clock
/// every 30 s for the ages.
public struct SlotQueueList: View {
    private let snapshot: SlotSnapshot
    private let onRunNext: ((SlotJob) -> Void)?
    private let onCancel: ((SlotJob) -> Void)?
    private let sessionName: (SessionID) -> String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `sessionName` titles each row by its session (nil: unknown, the row falls back to the folder name).
    public init(
        snapshot: SlotSnapshot, sessionName: @escaping (SessionID) -> String?, onRunNext: ((SlotJob) -> Void)?,
        onCancel: ((SlotJob) -> Void)?
    ) {
        self.snapshot = snapshot
        self.sessionName = sessionName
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
                SlotQueueRow(
                    job: job, presentation: SlotJobPresentation(job: job, sessionName: job.sessionID.flatMap(sessionName), now: now),
                    onRunNext: onRunNext, onCancel: onCancel)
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
}

/// One job: leading hammer/hourglass, title (tail-truncated) + pool chip + `×N` chip, detail line. On hover or keyboard
/// focus Cancel (⊗) replaces the leading glyph and Run next (↑) shows at the trailing edge. Hidden they are transparent,
/// take no clicks and leave the accessibility tree (VoiceOver skips invisible buttons) but stay keyboard-focusable, and
/// focusing one reveals both; the row's named accessibility actions cover VoiceOver. iOS has no hover: always shown.
private struct SlotQueueRow: View {
    private enum Action: Hashable { case runNext, cancel }

    let job: SlotJob
    let presentation: SlotJobPresentation
    let onRunNext: ((SlotJob) -> Void)?
    let onCancel: ((SlotJob) -> Void)?
    @State private var hovering = false
    @FocusState private var focus: Action?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsRunNext: Bool { onRunNext != nil && !presentation.isRunning }

    private var revealed: Bool {
        #if os(iOS)
        true
        #else
        hovering || focus != nil
        #endif
    }

    var body: some View {
        HStack(spacing: Spacing.m) {
            leading.frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Spacing.s) {
                    Text(verbatim: presentation.title).lineLimit(1).truncationMode(.tail)
                    chip(presentation.poolTag)
                    if let multiplier = presentation.multiplier { chip(multiplier) }
                }
                Text(verbatim: presentation.detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Spacing.s)
            if showsRunNext { runNextButton }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: revealed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        .accessibilityIdentifier("slots-row-\(presentation.id)")
        .accessibilityActions {
            if showsRunNext, presentation.canRunNext {
                Button(String(localized: "Run Next", bundle: #bundle)) { onRunNext?(job) }
            }
            if let onCancel {
                Button(String(localized: "Cancel Job", bundle: #bundle)) { onCancel(job) }
            }
        }
    }

    /// The state glyph; with a Cancel action, the Cancel button over it while revealed.
    @ViewBuilder private var leading: some View {
        let glyph = Image(systemName: presentation.isRunning ? "hammer" : "hourglass").foregroundStyle(.secondary)
        if let onCancel {
            ZStack {
                glyph.opacity(revealed ? 0 : 1).accessibilityHidden(true)
                Button(String(localized: "Cancel Job", bundle: #bundle), systemImage: "xmark.circle") { act { onCancel(job) } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .opacity(revealed ? 1 : 0)
                    .allowsHitTesting(revealed)
                    .focused($focus, equals: .cancel)
                    .help(presentation.isRunning
                        ? Text("Stop this job", bundle: #bundle)
                        : Text("Remove this job from the queue", bundle: #bundle))
                    .accessibilityIdentifier("slots-cancel-\(presentation.id)")
            }
        } else {
            glyph.accessibilityHidden(true)
        }
    }

    private var runNextButton: some View {
        Button(String(localized: "Run Next", bundle: #bundle), systemImage: "arrow.up.to.line") { act { onRunNext?(job) } }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(!presentation.canRunNext)
            .opacity(revealed ? 1 : 0)
            .allowsHitTesting(revealed)
            .focused($focus, equals: .runNext)
            .help(presentation.canRunNext
                ? Text("Run this session's jobs next", bundle: #bundle)
                : Text("No session uses this folder", bundle: #bundle))
            .accessibilityIdentifier("slots-run-next-\(presentation.id)")
    }

    /// Runs a clicked action and drops the hover: the job may move or leave the list under a still pointer, and
    /// `onHover` reports no exit for that.
    private func act(_ action: () -> Void) {
        hovering = false
        action()
    }

    private func chip(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.s)
            .background(.quaternary, in: Capsule())
            .fixedSize()
    }
}
