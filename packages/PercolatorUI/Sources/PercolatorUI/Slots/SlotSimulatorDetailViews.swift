import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a simulator's detail draws now: the device from the live snapshot (its figures move every 5 s, so never
/// `SlotQueue.shown`) with the samples, still and foreground app asked while it shows.
public struct SlotSimulatorDetailState {
    public let device: BootedSimulator
    public let detail: SlotSimulatorDetail
    public let samples: [SlotTimelineSample]
    public let picture: SlotSimulatorDetailModel.Picture?
    public let foregroundBundleID: String?
    public let now: Date

    public var summary: SlotSampleSummary? { SlotSampleSummary(samples: samples) }
    /// The charts' 15 minutes.
    public var window: ClosedRange<Date> { now.addingTimeInterval(-15 * 60)...now }
}

/// Hosts a simulator's detail (the Mac popover, the iOS page): runs `SlotSimulatorDetailModel` while on screen and draws
/// `content` for the device, nothing once it left the inventory (the presenter closes it).
public struct SlotSimulatorDetailReader<Content: View>: View {
    private let udid: String
    private let slots: SlotQueue
    private let section: SlotSimulatorSection
    private let sessionName: (SessionID) -> String?
    private let content: (SlotSimulatorDetailState) -> Content
    @State private var model: SlotSimulatorDetailModel

    public init(
        udid: String, slots: SlotQueue, section: SlotSimulatorSection, sessionName: @escaping (SessionID) -> String?,
        source: @escaping @MainActor () -> (any SlotSimulatorDetailSource)?,
        @ViewBuilder content: @escaping (SlotSimulatorDetailState) -> Content
    ) {
        self.udid = udid
        self.slots = slots
        self.section = section
        self.sessionName = sessionName
        self.content = content
        _model = State(initialValue: SlotSimulatorDetailModel(udid: udid, source: source))
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let device = slots.snapshot.simulators?.first(where: { $0.udid == udid }) {
                content(SlotSimulatorDetailState(
                    device: device,
                    detail: SlotSimulatorDetail(
                        device, owner: section.owner(device), keptBySession: device.keptBySessionID.flatMap(sessionName),
                        now: context.date),
                    samples: model.samples, picture: model.picture, foregroundBundleID: model.foregroundBundleID, now: context.date))
            }
        }
        .task { await model.run() }
    }
}

/// The still beside the name, runtime, reason chip and who keeps it.
public struct SlotSimulatorDetailHeader: View {
    private let state: SlotSimulatorDetailState
    private let showsRefreshMark: Bool

    public init(_ state: SlotSimulatorDetailState, showsRefreshMark: Bool) {
        self.state = state
        self.showsRefreshMark = showsRefreshMark
    }

    public var body: some View {
        HStack(alignment: .top, spacing: Spacing.l) {
            SlotSimulatorStill(
                picture: state.picture, symbol: state.detail.symbol, now: state.now, showsRefreshMark: showsRefreshMark)
            VStack(alignment: .leading, spacing: Spacing.s) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: state.detail.title).font(.headline)
                        .accessibilityIdentifier("slot-simulator-title")
                    Text(verbatim: state.detail.subtitle).font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("slot-simulator-subtitle")
                }
                HStack(spacing: Spacing.s) {
                    if let chip = state.detail.chip { SlotSimulatorChipView(chip: chip) }
                    if let warning = state.detail.warning { SlotSimulatorChipView(chip: warning) }
                }
                if let keptBy = state.detail.keptBy {
                    Text(verbatim: keptBy).font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("slot-simulator-kept-by")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The screen as it last looked, framed, with its age; the device's symbol when there is none.
private struct SlotSimulatorStill: View {
    static let width: CGFloat = 96
    static let height: CGFloat = 128

    let picture: SlotSimulatorDetailModel.Picture?
    let symbol: String
    let now: Date
    let showsRefreshMark: Bool

    var body: some View {
        if let picture, let image = PlatformImage.decoded(picture.jpeg) {
            let age = SlotSimulatorDetail.pictureAge(picture.takenAt, now: now)
            Image(platformImage: image)
                .resizable()
                .scaledToFit()
                .overlay(alignment: .bottom) {
                    HStack(spacing: Spacing.xs) {
                        Text(verbatim: age).monospacedDigit()
                        if showsRefreshMark { Image(systemName: "arrow.clockwise") }
                    }
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(.bottom, Spacing.s)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.black, lineWidth: 3))
                .frame(width: Self.width, height: Self.height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Screen, \(age)", bundle: #bundle))
                .accessibilityIdentifier("slot-simulator-picture")
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(.quaternary)
                .overlay(Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary))
                .frame(width: Self.width, height: Self.height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("No picture", bundle: #bundle))
                .accessibilityIdentifier("slot-simulator-placeholder")
        }
    }
}

/// A queue row's simulator details in the queue's popover (`slot-simulator-popover`): header, details, figures with charts and the
/// actions (`slot-simulator-open-session|keep|shutdown`). `dismiss` closes the popover before Open in
/// Session; Shut Down leaves it open (its question shows over it).
public struct SlotSimulatorPopover: View {
    private let udid: String
    private let slots: SlotQueue
    private let section: SlotSimulatorSection
    private let sessionName: (SessionID) -> String?
    private let source: @MainActor () -> (any SlotSimulatorDetailSource)?
    private let dismiss: () -> Void

    public init(
        udid: String, slots: SlotQueue, section: SlotSimulatorSection, sessionName: @escaping (SessionID) -> String?,
        source: @escaping @MainActor () -> (any SlotSimulatorDetailSource)?, dismiss: @escaping () -> Void
    ) {
        self.udid = udid
        self.slots = slots
        self.section = section
        self.sessionName = sessionName
        self.source = source
        self.dismiss = dismiss
    }

    public var body: some View {
        SlotSimulatorDetailReader(udid: udid, slots: slots, section: section, sessionName: sessionName, source: source) { state in
            VStack(alignment: .leading, spacing: Spacing.l) {
                SlotSimulatorDetailHeader(state, showsRefreshMark: true)
                details(state)
                if let summary = state.summary { figures(state, summary) }
                actions(state)
            }
        }
        .padding(Spacing.l)
        .frame(width: ContentWidth.slotSimulatorPopover)
        .presentationCompactAdaptation(.popover)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("slot-simulator-popover")
    }

    private func details(_ state: SlotSimulatorDetailState) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.m, verticalSpacing: Spacing.xs) {
            if let session = state.detail.session { row(Text("Session", bundle: #bundle), session, "session") }
            if let app = state.foregroundBundleID {
                row(Text("Running app", bundle: #bundle), SlotSimulatorDetail.foreground(app), "app")
            }
            if let booted = state.detail.booted { row(Text("Booted", bundle: #bundle), booted, "booted") }
            row(Text("Next", bundle: #bundle), state.detail.next, "next")
        }
        .font(.callout)
    }

    private func row(_ label: Text, _ value: String, _ id: String) -> some View {
        GridRow {
            label.foregroundStyle(.secondary).fixedSize()
            Text(verbatim: value)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("slot-simulator-\(id)")
        }
    }

    private func figures(_ state: SlotSimulatorDetailState, _ summary: SlotSampleSummary) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(verbatim: summary.line).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("slot-simulator-summary")
            SlotSampleCharts(samples: state.samples, summary: summary, window: state.window)
                .accessibilityIdentifier("slot-simulator-chart")
            HStack {
                Text("−15 min", bundle: #bundle)
                Spacer()
                Text("now", bundle: #bundle)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
    }

    private func actions(_ state: SlotSimulatorDetailState) -> some View {
        let device = state.device
        return HStack(spacing: Spacing.m) {
            Spacer(minLength: 0)
            if state.detail.showsOpenInSession, let open = section.onShowSession {
                Button(String(localized: "Open in Session", bundle: #bundle)) {
                    dismiss()
                    open(device)
                }
                .accessibilityIdentifier("slot-simulator-open-session")
            }
            if section.support.keep, let keep = section.onKeep {
                Button(String(localized: "Keep 30 min", bundle: #bundle)) { keep(device) }
                    .accessibilityIdentifier("slot-simulator-keep")
            }
            if section.support.shutDown, let shutDown = section.onShutDown {
                Button(String(localized: "Shut Down", bundle: #bundle), role: .destructive) {
                    shutDown(device)
                }
                .foregroundStyle(.red)
                .disabled(section.isShuttingDown(device))
                .accessibilityIdentifier("slot-simulator-shutdown")
            }
        }
        // As the job popover's: three of them fit without cutting a title.
        .controlSize(.small)
    }
}
