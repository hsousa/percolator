import Charts
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A job window's content (#707): header (`slot-job-title`, `slot-job-status`), notices (`slot-job-notice-<kind>`),
/// parent/children links (`slot-job-parent`, `slot-job-child-<id>`), events (`slot-job-events`), tests
/// (`slot-job-tests`), CPU/memory (`slot-job-chart`), the output tail (`slot-job-output`, follows the end unless
/// scrolled up) and, once ended, the exit footer (`slot-job-exit`, report link `slot-job-report`). Everything shown
/// comes from `SlotJobDetail`; while running the header re-reads the clock every second, once ended never. Too narrow
/// for the events beside the output (`SlotJobDetailLayout`, #708: iPhone) the events and output stack behind an
/// Output | Events switch (`slot-job-pane`).
public struct SlotJobDetailView: View {
    private let timeline: SlotTimeline
    private let children: [SlotTimelineSummary]
    private let onOpenJob: (String) -> Void
    private let onOpenReport: ((String) -> Void)?
    private let waitReason: @MainActor () -> SlotWaitReason?
    @State private var width: CGFloat = 0
    @State private var pane = SlotJobDetailLayout.Pane.output

    /// `onOpenJob` opens another job's window (parent, child); `onOpenReport` opens a hang/stall report path (nil: the
    /// path is only shown, selectable: the report is on another Mac). `waitReason` reads the job's live
    /// reason from the queue snapshot (`SlotWaitReason.of`: memory #696, build folder #815).
    public init(
        timeline: SlotTimeline, children: [SlotTimelineSummary], onOpenJob: @escaping (String) -> Void, onOpenReport: ((String) -> Void)?,
        waitReason: @escaping @MainActor () -> SlotWaitReason? = { nil }
    ) {
        self.waitReason = waitReason
        self.timeline = timeline
        self.children = children
        self.onOpenJob = onOpenJob
        self.onOpenReport = onOpenReport
    }

    public var body: some View {
        content(Self.detail(timeline, now: .now, waitReason: waitReason()))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("slot-job-window")
    }

    private static func detail(_ timeline: SlotTimeline, now: Date, waitReason: SlotWaitReason?) -> SlotJobDetail {
        SlotJobDetail(
            jobID: timeline.jobID, phase: timeline.phase, meta: timeline.meta, events: timeline.events,
            linesSkipped: timeline.linesSkipped, exit: timeline.exit, now: now, waitReason: waitReason)
    }

    private func content(_ detail: SlotJobDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Only the header's durations move with the clock, and not once the run ended.
            TimelineView(.animation(minimumInterval: 1, paused: detail.isEnded)) { context in
                SlotJobHeader(detail: detail.isEnded ? detail : Self.detail(timeline, now: context.date, waitReason: detail.waitReason))
            }
            .padding(Spacing.l)
            SlotJobNotices(notices: detail.notices)
            SlotJobLinks(parent: detail.parentJobID, children: children, onOpenJob: onOpenJob)
            Divider()
            switch detail.status {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("slot-job-loading")
            case .unavailable:
                SlotJobPlaceholder(
                    symbol: "clock.badge.questionmark", title: String(localized: "No timeline", bundle: #bundle),
                    detail: String(localized: "This run's xcslot wrote none (an older version), or it was pruned.", bundle: #bundle))
                    .accessibilityIdentifier("slot-job-unavailable")
            default:
                switch SlotJobDetailLayout(width: width) {
                case .split:
                    HStack(alignment: .top, spacing: 0) {
                        SlotJobEvents(rows: detail.rows).frame(width: ContentWidth.slotJobEvents)
                        Divider()
                        VStack(alignment: .leading, spacing: 0) {
                            SlotJobMetrics(samples: timeline.samples, tests: detail.tests).padding(Spacing.l)
                            Divider()
                            output(detail)
                        }
                    }
                case .stacked:
                    stacked(detail)
                }
                if detail.isEnded { SlotJobExitFooter(detail: detail, onOpenReport: onOpenReport) }
            }
        }
    }

    private func output(_ detail: SlotJobDetail) -> some View {
        SlotJobOutput(
            lines: timeline.lines, firstLineNumber: timeline.firstLineNumber, status: detail.status,
            notCaptured: detail.notices.contains(.outputNotCaptured))
    }

    /// Metrics, then the switch over the rest of the height (#708).
    private func stacked(_ detail: SlotJobDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SlotJobMetrics(samples: timeline.samples, tests: detail.tests).padding(Spacing.l)
            Picker(String(localized: "Show", bundle: #bundle), selection: $pane) {
                ForEach(SlotJobDetailLayout.Pane.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, Spacing.l)
            .padding(.bottom, Spacing.m)
            .accessibilityIdentifier("slot-job-pane")
            Divider()
            // The output stays built under the events: switching panes keeps its scroll position and whether it
            // follows the end. The events exist only while picked (not in the accessibility tree otherwise).
            ZStack {
                output(detail).opacity(pane == .output ? 1 : 0).allowsHitTesting(pane == .output)
                    .accessibilityHidden(pane != .output)
                if pane == .events {
                    SlotJobEvents(rows: detail.rows).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
    }
}

private struct SlotJobHeader: View {
    let detail: SlotJobDetail

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                Text(verbatim: detail.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("slot-job-title")
                if let pool = detail.poolTag { SlotJobChip(text: pool) }
                if let multiplier = detail.multiplier { SlotJobChip(text: multiplier) }
            }
            if let location = detail.location {
                Text(verbatim: location).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: Spacing.m) {
                Label(detail.statusText, systemImage: detail.waitSymbol ?? Self.symbol(detail.status))
                    .foregroundStyle(Self.isFailure(detail.status) ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: detail.statusText))
                    .accessibilityIdentifier("slot-job-status")
                if let waited = detail.waited { Text("Waited \(waited)", bundle: #bundle).foregroundStyle(.secondary) }
                if let ran = detail.ran { Text("Ran \(ran)", bundle: #bundle).foregroundStyle(.secondary) }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    static func symbol(_ status: SlotJobDetail.Status) -> String {
        switch status {
        case .loading: "ellipsis.circle"
        case .unavailable: "questionmark.circle"
        case .waiting: "hourglass"
        case .running: "hammer"
        case .exited(0): "checkmark.circle"
        case .exited: "xmark.circle"
        case .endedWithoutExit: "questionmark.circle"
        }
    }

    static func isFailure(_ status: SlotJobDetail.Status) -> Bool {
        switch status {
        case .exited(let code): code != 0
        case .endedWithoutExit: true
        default: false
        }
    }
}

private struct SlotJobChip: View {
    let text: String

    var body: some View {
        Text(verbatim: text).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.s).background(.quaternary, in: Capsule()).fixedSize()
    }
}

private struct SlotJobNotices: View {
    let notices: [SlotJobDetail.Notice]

    var body: some View {
        ForEach(notices, id: \.self) { notice in
            Label(notice.text, systemImage: notice.symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.l)
                .padding(.bottom, Spacing.s)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("slot-job-notice-\(notice.id)")
        }
    }
}

/// The enclosing run and the runs nested in this one, each opening its own window.
private struct SlotJobLinks: View {
    let parent: String?
    let children: [SlotTimelineSummary]
    let onOpenJob: (String) -> Void

    var body: some View {
        if parent != nil || !children.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let parent {
                    Button { onOpenJob(parent) } label: {
                        Label { Text("Part of \(parent)", bundle: #bundle) } icon: { Image(systemName: "arrow.up.left") }
                    }
                    .linkButtonStyle()
                    .accessibilityIdentifier("slot-job-parent")
                }
                ForEach(children) { child in
                    let title = [child.label, child.command].first { !$0.isEmpty } ?? child.jobID
                    Button { onOpenJob(child.jobID) } label: {
                        Label { Text(verbatim: "\(title) · \(child.jobID)") } icon: { Image(systemName: "arrow.turn.down.right") }
                    }
                    .linkButtonStyle()
                    .accessibilityIdentifier("slot-job-child-\(child.jobID)")
                }
            }
            .font(.caption)
            .padding(.horizontal, Spacing.l)
            .padding(.bottom, Spacing.s)
        }
    }
}

private struct SlotJobEvents: View {
    let rows: [SlotJobDetail.Row]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.s) {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                        Image(systemName: row.symbol).foregroundStyle(row.isAlert ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: row.text).lineLimit(3)
                            Text(row.at, format: .dateTime.hour().minute().second()).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("slot-job-event-\(row.id)")
                }
            }
            .padding(Spacing.l)
        }
        .defaultScrollAnchor(.bottom)
        .accessibilityIdentifier("slot-job-events")
    }
}

private struct SlotJobMetrics: View {
    let samples: [SlotTimelineSample]
    let tests: SlotJobDetail.TestProgress

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if !tests.isEmpty { testLine }
            if let summary = SlotSampleSummary(samples: samples) {
                Text("CPU \(summary.cpu) · Memory \(summary.memory) (peak \(summary.peakMemory)) · \(summary.processes) processes", bundle: #bundle)
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                HStack(spacing: Spacing.l) {
                    Chart(samples, id: \.at) { LineMark(x: .value("Time", $0.at), y: .value("CPU %", $0.cpuPercent)) }
                    Chart(samples, id: \.at) {
                        LineMark(x: .value("Time", $0.at), y: .value("GB", Double($0.footprintBytes) / 1_000_000_000))
                            .foregroundStyle(.orange)
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: 80)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("CPU \(summary.cpu), memory \(summary.memory)", bundle: #bundle))
                .accessibilityIdentifier("slot-job-chart")
            }
        }
    }

    private var testLine: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            let summary = String(
                localized: "\(tests.passed) passed · \(tests.failed) failed · \(tests.skipped) skipped · \(tests.running.count) running",
                bundle: #bundle)
            Text(verbatim: summary).font(.caption.weight(.medium)).monospacedDigit()
                .foregroundStyle(tests.failed > 0 ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .accessibilityIdentifier("slot-job-tests")
            if !tests.running.isEmpty {
                Text(verbatim: tests.running.suffix(5).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
                    .accessibilityIdentifier("slot-job-tests-running")
            }
        }
    }
}

/// The output tail: follows the end while scrolled there (`SlotOutputFollow`), stays put once scrolled up.
private struct SlotJobOutput: View {
    let lines: [String]
    /// `lines[0]`'s number: rows keep their identity as older lines drop (a scrolled-up reader's line stays put).
    let firstLineNumber: Int
    let status: SlotJobDetail.Status
    let notCaptured: Bool
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var following = true

    var body: some View {
        if lines.isEmpty {
            SlotJobPlaceholder(symbol: notCaptured ? "terminal" : "text.alignleft", title: placeholderTitle, detail: nil)
                .accessibilityIdentifier("slot-job-output-empty")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(firstLineNumber..<(firstLineNumber + lines.count), id: \.self) { number in
                        Text(verbatim: lines[number - firstLineNumber]).font(.system(.caption, design: .monospaced)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textSelection(.enabled)
                .padding(Spacing.m)
            }
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                SlotOutputFollow.isAtBottom(
                    offsetY: geometry.contentOffset.y, visibleHeight: geometry.containerSize.height, contentHeight: geometry.contentSize.height)
            } action: { _, atBottom in
                following = atBottom
            }
            // The end line's number: still moves once the count stays at the cap.
            .onChange(of: firstLineNumber + lines.count) {
                if following { position.scrollTo(edge: .bottom) }
            }
            .background(Color.platformTextBackground)
            .accessibilityIdentifier("slot-job-output")
        }
    }

    private var placeholderTitle: String {
        if notCaptured { return String(localized: "Output not captured", bundle: #bundle) }
        if status == .waiting { return String(localized: "No output yet", bundle: #bundle) }
        return String(localized: "No output", bundle: #bundle)
    }
}

private struct SlotJobExitFooter: View {
    let detail: SlotJobDetail
    let onOpenReport: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Divider()
            HStack(spacing: Spacing.m) {
                let text = detail.ran.map { "\(detail.statusText) · \(String(localized: "ran \($0)", bundle: #bundle))" } ?? detail.statusText
                Text(verbatim: text).font(.callout.weight(.medium)).monospacedDigit()
                    .accessibilityIdentifier("slot-job-exit")
                Spacer(minLength: 0)
                if let report = detail.report { reportLink(report) }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
        }
    }

    @ViewBuilder private func reportLink(_ report: SlotJobDetail.Report) -> some View {
        let title = report.kind == .hang
            ? String(localized: "Hang report", bundle: #bundle) : String(localized: "Stall report", bundle: #bundle)
        if let onOpenReport {
            Button(title) { onOpenReport(report.path) }
                .linkButtonStyle()
                .help(Text(verbatim: report.path))
                .accessibilityIdentifier("slot-job-report")
        } else {
            Text(verbatim: "\(title): \(report.path)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("slot-job-report")
        }
    }
}

private struct SlotJobPlaceholder: View {
    let symbol: String
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: Spacing.s) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tertiary)
            Text(verbatim: title).foregroundStyle(.secondary)
            if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }
        .padding(Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
