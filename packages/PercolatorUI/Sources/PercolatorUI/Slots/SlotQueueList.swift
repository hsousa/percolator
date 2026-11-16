import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The machine-wide build/test queue: a budget meter per pool (`slots-pool-<name>`), then every job in the daemon's
/// order (per pool, running before waiting), each a row `slots-row-<id>` (`SlotQueueRow`) with Run next
/// (`slots-run-next-<id>`, waiting jobs only, enabled for a known session) and Cancel (`slots-cancel-<id>`), present in
/// the accessibility tree only while revealed (hover/focus). A nil action hides its buttons (the menu bar helper has no
/// Cancel). Asking before stopping a running job is the host's (`onCancel` gets every job). Re-reads the clock
/// every 30 s for the ages. With `summarizesWaiting` (the footer card, `SlotQueueSections`) running jobs come first and
/// three or more waiting jobs fold into one row `slots-waiting-summary` whose popover (`slots-waiting-popover`) lists
/// them all with the same rows and actions.
public struct SlotQueueList: View {
    private let snapshot: SlotSnapshot
    private let onRunNext: ((SlotJob) -> Void)?
    private let onCancel: ((SlotJob) -> Void)?
    private let onOpen: ((SlotJob) -> Void)?
    private let sessionName: (SessionID) -> String?
    private let summarizesWaiting: Bool
    @State private var showsWaiting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `sessionName` titles each row by its session (nil: unknown, the row falls back to the folder name). `onOpen`:
    /// clicking a row (outside its buttons) or its Show Details action opens the job's window (#707).
    public init(
        snapshot: SlotSnapshot, sessionName: @escaping (SessionID) -> String?, onRunNext: ((SlotJob) -> Void)?,
        onCancel: ((SlotJob) -> Void)?, onOpen: ((SlotJob) -> Void)? = nil, summarizesWaiting: Bool = false
    ) {
        self.snapshot = snapshot
        self.onOpen = onOpen
        self.sessionName = sessionName
        self.onRunNext = onRunNext
        self.onCancel = onCancel
        self.summarizesWaiting = summarizesWaiting
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(now: context.date)
        }
    }

    private func content(now: Date) -> some View {
        let sections = SlotQueueSections(jobs: snapshot.jobs, summarizesWaiting: summarizesWaiting)
        return VStack(alignment: .leading, spacing: Spacing.m) {
            Grid(alignment: .leading, horizontalSpacing: Spacing.m, verticalSpacing: Spacing.m) {
                ForEach(snapshot.pools, id: \.name) { pool in
                    meter(SlotPoolPresentation(pool: pool))
                }
            }
            if !snapshot.pools.isEmpty, !snapshot.jobs.isEmpty { Divider() }
            ForEach(sections.listedJobs) { job in
                row(job, now: now).transition(.opacity)
            }
            if case .summarized(let waiting) = sections.waiting {
                waitingSummary(waiting, now: now).transition(.opacity)
            }
        }
        // The popover hangs off the summary row: once it is gone, so is the presentation (never reopened by itself).
        .onChange(of: sections.isSummarized) { _, summarized in
            if !summarized { showsWaiting = false }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: snapshot.jobs.map(\.id))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: snapshot.pools.map(\.name))
    }

    private func row(_ job: SlotJob, now: Date) -> some View {
        SlotQueueRow(
            job: job, presentation: SlotJobPresentation(job: job, sessionName: job.sessionID.flatMap(sessionName), now: now),
            onRunNext: onRunNext, onCancel: onCancel, onOpen: onOpen)
    }

    /// The folded waiting jobs: one row (`n waiting · next: <session>`) opening a popover with every waiting job.
    private func waitingSummary(_ waiting: [SlotJob], now: Date) -> some View {
        let summary = SlotWaitingSummary(waiting: waiting, sessionName: sessionName)
        return Button {
            showsWaiting = true
        } label: {
            HStack(spacing: Spacing.m) {
                Image(systemName: "hourglass").foregroundStyle(.secondary).frame(width: 16)
                Text(verbatim: summary.text).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: Spacing.s)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text("Show every waiting job", bundle: #bundle))
        .accessibilityLabel(Text(verbatim: summary.accessibilityLabel))
        .accessibilityIdentifier("slots-waiting-summary")
        .popover(isPresented: $showsWaiting, arrowEdge: .trailing) {
            SlotWaitingPopover(waiting: waiting) { row($0, now: now) }
        }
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

/// Every waiting job in queue order, with the rows' own hover and accessibility actions; fits its rows up to
/// `SlotQueueListMetrics.popoverMaxHeight`, then scrolls. Its own view so the measured height starts fresh with each presentation.
private struct SlotWaitingPopover<Row: View>: View {
    let waiting: [SlotJob]
    @ViewBuilder let row: (SlotJob) -> Row
    @State private var contentHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.m) {
                ForEach(waiting) { row($0).transition(.opacity) }
            }
            .padding(Spacing.m)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: waiting.map(\.id))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: ContentWidth.slotWaitingPopover, height: SlotQueueListMetrics.popoverHeight(content: contentHeight))
        .presentationCompactAdaptation(.popover)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("slots-waiting-popover")
    }
}

/// The waiting popover's height. Pure.
enum SlotQueueListMetrics {
    static let popoverMaxHeight: CGFloat = 420
    /// Fits the rows up to `popoverMaxHeight`, then scrolls; before the first measurement a minimal height.
    static func popoverHeight(content: CGFloat) -> CGFloat {
        min(max(content, 44), popoverMaxHeight)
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
    let onOpen: ((SlotJob) -> Void)?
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
        // The row's own buttons take their clicks first; anywhere else opens the job's window.
        .onTapGesture { if let onOpen { act { onOpen(job) } } }
        .help(onOpen == nil ? Text(verbatim: "") : Text("Show this job's output and progress", bundle: #bundle))
        .onHover { hovering = $0 }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: revealed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        .accessibilityIdentifier("slots-row-\(presentation.id)")
        .accessibilityActions {
            if let onOpen {
                Button(String(localized: "Show Details", bundle: #bundle)) { onOpen(job) }
            }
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
