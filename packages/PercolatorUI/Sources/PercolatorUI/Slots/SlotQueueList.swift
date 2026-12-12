import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The machine-wide build/test queue (#746): a budget meter per gating pool (`slots-pool-<name>`,
/// `SlotPoolPresentation.metered`), then every row in order (`SlotQueueEntry`: the daemon's jobs, per pool running
/// before waiting, a just-finished one ahead of its pool's), each `slots-row-<id>` (`SlotQueueRow`) with Run next
/// (`slots-run-next-<id>`, waiting jobs only, enabled for a known session) and Cancel (`slots-cancel-<id>`), present in
/// the accessibility tree only while revealed (hover/focus); a finished row has neither. A nil action hides its buttons
/// (the menu bar helper has no Cancel). Asking before stopping a running job is the host's (`onCancel` gets every job).
/// With booted simulators (`simulators(_:)`, ADR 0044) a `build-queue-sim-meter` follows the pool meters and, when the
/// section shows its rows, "Jobs · n" and "Simulators · n" each head their rows.
/// Re-reads the clock every 30 s for the ages. With `maxListHeight` the rows scroll past it (the meters stay), jobs and
/// simulators each on their own (`SlotQueueListMetrics.split`).
/// Clicking a row (or its Show Details action) opens `detail` in a popover anchored to it (the footer card), else calls
/// `onOpen` (the menu bar helper opens the job's window); `onDetailShown`/`onDetailHidden` report the job whose popover
/// shows (hidden also when the list goes away with one open).
public struct SlotQueueList<Detail: View>: View {
    private let pools: [SlotPool]
    private let entries: [SlotQueueEntry]
    private let sessionName: (SessionID) -> String?
    private let projectTile: (SlotJob) -> SlotProjectTile
    private let onRunNext: ((SlotJob) -> Void)?
    private let onCancel: ((SlotJob) -> Void)?
    private let onOpen: ((SlotJob) -> Void)?
    private let detail: ((SlotJob) -> Detail)?
    private let onDetailShown: (String) -> Void
    private let onDetailHidden: (String) -> Void
    private let maxListHeight: CGFloat?
    private var simulatorSection: SlotSimulatorSection?
    @State private var openJob: String?
    @State private var openSimulator: String?
    @State private var jobsHeight: CGFloat = 0
    @State private var simulatorsHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `sessionName` titles each row by its session (nil: unknown, the row falls back to the folder name);
    /// `projectTile` names the project tile drawn before it.
    public init(
        pools: [SlotPool], entries: [SlotQueueEntry], sessionName: @escaping (SessionID) -> String?,
        projectTile: @escaping (SlotJob) -> SlotProjectTile, onRunNext: ((SlotJob) -> Void)?, onCancel: ((SlotJob) -> Void)?,
        maxListHeight: CGFloat? = nil, onDetailShown: @escaping (String) -> Void = { _ in },
        onDetailHidden: @escaping (String) -> Void = { _ in }, detail: ((SlotJob) -> Detail)?
    ) {
        self.pools = pools
        self.entries = entries
        self.sessionName = sessionName
        self.projectTile = projectTile
        self.onRunNext = onRunNext
        self.onCancel = onCancel
        self.maxListHeight = maxListHeight
        self.onDetailShown = onDetailShown
        self.onDetailHidden = onDetailHidden
        self.detail = detail
        onOpen = nil
    }

    /// The host's booted simulators; nil draws none.
    public func simulators(_ section: SlotSimulatorSection?) -> Self {
        var list = self
        list.simulatorSection = section
        return list
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(now: context.date)
        }
        .onChange(of: openJob) { old, new in
            if let old { onDetailHidden(old) }
            if let new { onDetailShown(new) }
        }
        .onDisappear { if let openJob { onDetailHidden(openJob) } }
        // A popover hangs off its row: once the row is gone, so is the presentation (never reopened by itself).
        .onChange(of: entries.map(\.id)) { _, ids in
            if let openJob, !ids.contains(openJob) { self.openJob = nil }
        }
        .onChange(of: simulatorSection?.simulators.map(\.udid)) { _, udids in
            if let openSimulator, udids?.contains(openSimulator) != true { self.openSimulator = nil }
        }
    }

    private func content(now: Date) -> some View {
        let meters = SlotPoolPresentation.metered(pools)
        let hasMeters = !meters.isEmpty || simulatorSection != nil
        let booted = simulatorSection.flatMap { $0.showsRows ? $0 : nil }
        let heights = SlotQueueListMetrics.split(
            jobs: entries.isEmpty ? 0 : jobsHeight, simulators: booted == nil ? 0 : simulatorsHeight,
            budget: maxListHeight ?? .infinity)
        return VStack(alignment: .leading, spacing: Spacing.m) {
            if hasMeters {
                Grid(alignment: .leading, horizontalSpacing: Spacing.m, verticalSpacing: Spacing.m) {
                    ForEach(meters) { meter($0) }
                    if let simulatorSection { simulatorMeter(simulatorSection.meter) }
                }
            }
            // The section headers separate where there are simulator rows.
            if hasMeters, !entries.isEmpty, booted == nil { Divider() }
            if !entries.isEmpty {
                if booted != nil { header(Text("Jobs · \(entries.count)", bundle: #bundle)) }
                section(height: heights.jobs, measured: $jobsHeight) {
                    ForEach(entries) { row($0, now: now).transition(.opacity) }
                }
            }
            if let booted {
                header(Text("Simulators · \(booted.simulators.count)", bundle: #bundle))
                section(height: heights.simulators, measured: $simulatorsHeight) {
                    ForEach(booted.simulators) { simulatorRow($0, in: booted).transition(.opacity) }
                }
                // The rows' hover highlight reaches `Spacing.xs` past the jobs' edges.
                .padding(.horizontal, Self.highlightOutset)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: entries.map(\.id))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: meters.map(\.id))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: simulatorSection?.simulators.map(\.udid))
    }

    private static var highlightOutset: CGFloat {
        #if os(macOS)
        -Spacing.xs
        #else
        0
        #endif
    }

    private func header(_ text: Text) -> some View {
        text.font(.caption2.weight(.semibold)).textCase(.uppercase).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
    }

    /// One run of rows: with `maxListHeight` they scroll within `height`, else they just stack.
    @ViewBuilder private func section(
        height: CGFloat, measured: Binding<CGFloat>, @ViewBuilder rows content: () -> some View
    ) -> some View {
        let rows = VStack(alignment: .leading, spacing: Spacing.m) { content() }
        if maxListHeight != nil {
            SlotCappedRows(height: height, measured: measured) { rows }
        } else {
            rows
        }
    }

    private func row(_ entry: SlotQueueEntry, now: Date) -> some View {
        let presentation = SlotJobPresentation(entry: entry, sessionName: entry.job.sessionID.flatMap(sessionName), now: now)
        let finished = entry.finish != nil
        return SlotQueueRow(
            job: entry.job, presentation: presentation, tile: projectTile(entry.job),
            onRunNext: finished ? nil : onRunNext, onCancel: finished ? nil : onCancel,
            onOpen: detail != nil ? { openJob = $0.id } : onOpen
        )
        .popover(isPresented: presented(entry.id), opening: .trailing) {
            if let detail { detail(entry.job) }
        }
    }

    @ViewBuilder private func simulatorRow(_ simulator: BootedSimulator, in section: SlotSimulatorSection) -> some View {
        let udid = simulator.udid
        if let detail = section.detail {
            SlotSimulatorRow(simulator, in: section, isOpen: openSimulator == udid) { openSimulator = udid }
                .popover(
                    isPresented: Binding(
                        get: { openSimulator == udid },
                        set: { shown in
                            if shown { openSimulator = udid } else if openSimulator == udid { openSimulator = nil }
                        }),
                    opening: .trailing
                ) {
                    detail(simulator) { openSimulator = nil }
                }
        } else {
            SlotSimulatorRow(simulator, in: section)
        }
    }

    private func presented(_ id: String) -> Binding<Bool> {
        Binding(
            get: { openJob == id },
            set: { shown in
                if shown { openJob = id } else if openJob == id { openJob = nil }
            })
    }

    /// One `GridRow` per pool: name | bar | "used of budget", so every pool's bar has the same x and width. The bar is
    /// the footer's `UsageMeter`: an empty track at 0.
    private func meter(_ pool: SlotPoolPresentation) -> some View {
        GridRow {
            Text(verbatim: pool.displayTitle).font(.caption.weight(.semibold)).lineLimit(1)
                .footerAnchor("slots-pool-\(pool.title)", .label)
            UsageMeter(fraction: pool.fraction, elapsed: nil, fill: AnyShapeStyle(Color.accentColor), barHeight: SidebarFooterMetrics.barHeight)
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

    private func simulatorMeter(_ meter: SlotSimulatorMeter) -> some View {
        GridRow {
            Text("Simulators", bundle: #bundle).font(.caption.weight(.semibold)).lineLimit(1)
                .footerAnchor("build-queue-sim-meter", .label)
            SlotSimulatorMeterBar(meter: meter)
                .gridColumnAlignment(.leading)
                .footerAnchor("build-queue-sim-meter", .bar)
            Text(verbatim: meter.text).font(.caption).monospacedDigit()
                .foregroundStyle(meter.isOverCap ? AnyShapeStyle(Color.statusWaitingText) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .gridColumnAlignment(.trailing)
                .footerAnchor("build-queue-sim-meter", .percent)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: meter.accessibilityLabel))
        .accessibilityIdentifier("build-queue-sim-meter")
    }
}

/// Rows scrolling within `height`; reports their natural height in `measured`. A cut-off last row plus a fade says
/// there is more below.
private struct SlotCappedRows<Rows: View>: View {
    let height: CGFloat
    @Binding var measured: CGFloat
    @ViewBuilder let rows: Rows
    @State private var moreBelow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                // The first measure sets the height at once; later ones move to it.
                if measured > 0 {
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { measured = new }
                } else {
                    measured = new
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height < $0.contentSize.height - 1 } action: { _, new in
            moreBelow = new
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                // Always laid out: only its end colour animates, so the fade appears in place.
                LinearGradient(colors: [.black, moreBelow ? .clear : .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: SlotQueueListMetrics.fadeHeight)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: moreBelow)
        .frame(height: height)
    }
}

extension SlotQueueList where Detail == EmptyView {
    /// Rows open nothing in place: a click calls `onOpen` (the menu bar helper opens the job's window).
    public init(
        pools: [SlotPool], entries: [SlotQueueEntry], sessionName: @escaping (SessionID) -> String?,
        projectTile: @escaping (SlotJob) -> SlotProjectTile, onRunNext: ((SlotJob) -> Void)?, onCancel: ((SlotJob) -> Void)?,
        onOpen: ((SlotJob) -> Void)? = nil, maxListHeight: CGFloat? = nil
    ) {
        self.pools = pools
        self.entries = entries
        self.sessionName = sessionName
        self.projectTile = projectTile
        self.onRunNext = onRunNext
        self.onCancel = onCancel
        self.onOpen = onOpen
        detail = nil
        onDetailShown = { _ in }
        onDetailHidden = { _ in }
        self.maxListHeight = maxListHeight
    }
}

/// The scrolling heights of the jobs and the booted simulators. Pure.
enum SlotQueueListMetrics {
    /// Past this the rows scroll (jobs and simulators together), so the session list keeps the sidebar.
    static let listMaxHeight: CGFloat = 260
    static let fadeHeight: CGFloat = 24

    /// Each takes its rows' height up to half of `budget` (3 rows of 6), plus whatever the other leaves unused. Takes
    /// only measured heights, so the result moves continuously with them and never shrinks as rows are added.
    static func split(
        jobs: CGFloat, simulators: CGFloat, budget: CGFloat = listMaxHeight
    ) -> (jobs: CGFloat, simulators: CGFloat) {
        let jobs = max(jobs, 0), simulators = max(simulators, 0)
        let half = budget / 2
        return (min(jobs, max(half, budget - simulators)), min(simulators, max(half, budget - jobs)))
    }
}

/// One job (#746): leading state glyph (muted spinner running, dotted circle waiting, exit glyph finished), then the
/// project's tile and the session's name with the age trailing, the lane below. On hover or keyboard focus Cancel (⊗)
/// replaces the leading glyph and Run next (↑) shows at the trailing edge. Hidden they are transparent, take no clicks
/// and leave the accessibility tree (VoiceOver skips invisible buttons) but stay keyboard-focusable, and focusing one
/// reveals both; the row's named accessibility actions cover VoiceOver. iOS has no hover: always shown.
private struct SlotQueueRow: View {
    private enum Action: Hashable { case runNext, cancel }
    /// The project tile's size on line 1.
    static let tileSize: CGFloat = 14
    /// Space the Run next button takes while revealed; none otherwise.
    static let runNextWidth: CGFloat = 20

    let job: SlotJob
    let presentation: SlotJobPresentation
    let tile: SlotProjectTile
    let onRunNext: ((SlotJob) -> Void)?
    let onCancel: ((SlotJob) -> Void)?
    let onOpen: ((SlotJob) -> Void)?
    @State private var hovering = false
    @FocusState private var focus: Action?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsRunNext: Bool { onRunNext != nil && presentation.state == .waiting }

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
                    ProjectTile(icon: tile.icon, tint: tile.tint, image: tile.image)
                        .environment(\.sidebarGeometry, .macTile(side: Self.tileSize))
                    Text(verbatim: presentation.title).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: Spacing.s)
                    Text(verbatim: presentation.elapsed).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        .fixedSize()
                }
                Text(verbatim: presentation.lane)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if showsRunNext { runNextButton }
        }
        .contentShape(Rectangle())
        // The row's own buttons take their clicks first; anywhere else opens the job's details.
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
        if let onCancel {
            ZStack {
                glyph.opacity(revealed ? 0 : 1)
                Button(String(localized: "Cancel Job", bundle: #bundle), systemImage: "xmark.circle") { act { onCancel(job) } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .opacity(revealed ? 1 : 0)
                    .allowsHitTesting(revealed)
                    .focused($focus, equals: .cancel)
                    .help(presentation.state == .running
                        ? Text("Stop this job", bundle: #bundle)
                        : Text("Remove this job from the queue", bundle: #bundle))
                    .accessibilityIdentifier("slots-cancel-\(presentation.id)")
            }
        } else {
            glyph
        }
    }

    @ViewBuilder private var glyph: some View {
        Group {
            if let symbol = presentation.symbol {
                Image(systemName: symbol)
                    .foregroundStyle(presentation.state.isFailure ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(.secondary))
            } else {
                GlyphSpinner(color: .secondary).frame(width: SidebarMetrics.glyph, height: SidebarMetrics.glyph)
            }
        }
        .accessibilityHidden(true)
    }

    private var runNextButton: some View {
        Button(String(localized: "Run Next", bundle: #bundle), systemImage: "arrow.up.to.line") { act { onRunNext?(job) } }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(!presentation.canRunNext)
            .opacity(revealed ? 1 : 0)
            .allowsHitTesting(revealed)
            .frame(width: revealed ? Self.runNextWidth : 0)
            .clipped()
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
}
