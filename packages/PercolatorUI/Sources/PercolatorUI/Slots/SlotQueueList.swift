import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The machine-wide build/test queue (#746): a budget meter per gating pool (`slots-pool-<name>`,
/// `SlotPoolPresentation.metered`), then every row in order (`SlotQueueEntry`: the daemon's jobs, per pool running
/// before waiting, a just-finished one ahead of its pool's), each `slots-row-<id>` (`SlotQueueRow`) with Run next
/// (`slots-run-next-<id>`, waiting jobs only, enabled for a known session) and Cancel (`slots-cancel-<id>`), present in
/// the accessibility tree only while revealed (hover/focus); a finished row has neither. A nil action hides its buttons
/// (the menu bar helper has no Cancel). Asking before stopping a running job is the host's (`onCancel` gets every job).
/// Re-reads the clock every 30 s for the ages. With `maxListHeight` the rows scroll past it (the meters stay).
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
    @State private var openJob: String?
    @State private var rowsHeight: CGFloat = 0
    @State private var moreBelow = false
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
    }

    private func content(now: Date) -> some View {
        let meters = SlotPoolPresentation.metered(pools)
        return VStack(alignment: .leading, spacing: Spacing.m) {
            if !meters.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: Spacing.m, verticalSpacing: Spacing.m) {
                    ForEach(meters) { meter($0) }
                }
            }
            if !meters.isEmpty, !entries.isEmpty { Divider() }
            if !entries.isEmpty { list(now: now) }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: entries.map(\.id))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: meters.map(\.id))
    }

    @ViewBuilder private func list(now: Date) -> some View {
        let rows = VStack(alignment: .leading, spacing: Spacing.m) {
            ForEach(entries) { row($0, now: now).transition(.opacity) }
        }
        if maxListHeight != nil {
            ScrollView {
                rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height < $0.contentSize.height - 1 } action: { _, new in
                moreBelow = new
            }
            // A cut-off last row plus a fade says there is more below.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: moreBelow ? SlotQueueListMetrics.fadeHeight : 0)
                }
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: moreBelow)
            .frame(height: SlotQueueListMetrics.listHeight(content: rowsHeight, rowCount: entries.count))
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
        .popover(isPresented: presented(entry.id), arrowEdge: .trailing) {
            if let detail { detail(entry.job) }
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

/// The job list's height. Pure.
enum SlotQueueListMetrics {
    /// Past this the rows scroll, so the session list keeps the sidebar.
    static let listMaxHeight: CGFloat = 260
    /// Up to this many rows show whole; more cut the last visible one in half and scroll.
    static let fullRows = 7
    static let fadeHeight: CGFloat = 24
    /// All rows up to `fullRows`, else `fullRows - 0.5` rows' height (rows are uniform).
    static func listHeight(content: CGFloat, rowCount: Int) -> CGFloat {
        guard rowCount > fullRows else { return max(content, 0) }
        return max(content, 0) / CGFloat(rowCount) * (CGFloat(fullRows) - 0.5)
    }
    /// Fits the rows up to `maxHeight`, then scrolls.
    static func listHeight(content: CGFloat, maxHeight: CGFloat = listMaxHeight) -> CGFloat {
        min(max(content, 0), maxHeight)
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
                        .environment(\.sidebarGeometry, .mac)
                        .scaleEffect(Self.tileSize / SidebarMetrics.tile)
                        .frame(width: Self.tileSize, height: Self.tileSize)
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
