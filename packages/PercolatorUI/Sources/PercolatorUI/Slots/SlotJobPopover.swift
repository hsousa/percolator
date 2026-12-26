import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A queue row's job details in the queue's popover (#746, `slot-job-popover`): the job window's `SlotJobDetailView` at a fixed
/// size, over a `SlotJobWindowModel` whose lease on the job's timeline (the `slots.follow`) lives while it shows.
/// Footer actions: Show Session (`slot-job-show-session`, only for a job with a session) and Open in Window
/// (`slot-job-open-window`, pins a long run).
public struct SlotJobPopover: View {
    private let id: SlotJobWindowID
    private let registry: SlotTimelineRegistry?
    private let source: @MainActor () -> (any SlotTimelineSource)?
    private let onOpenWindow: () -> Void
    private let onShowSession: (() -> Void)?
    private let onOpenJob: (String) -> Void
    private let onOpenReport: ((String) -> Void)?
    private let waitReason: @MainActor () -> SlotWaitReason?
    private let sessionName: (SessionID) -> String?
    private let width: CGFloat
    @State private var model: SlotJobWindowModel?

    /// `registry` nil: the host is gone (the unavailable state). `onOpenJob` opens a parent or child run's window;
    /// `onOpenReport`, `sessionName` and `waitReason` as `SlotJobDetailView`'s.
    public init(
        id: SlotJobWindowID, registry: SlotTimelineRegistry?, source: @escaping @MainActor () -> (any SlotTimelineSource)?,
        onOpenWindow: @escaping () -> Void, onShowSession: (() -> Void)?, onOpenJob: @escaping (String) -> Void,
        onOpenReport: ((String) -> Void)?, sessionName: @escaping (SessionID) -> String?,
        waitReason: @escaping @MainActor () -> SlotWaitReason? = { nil },
        width: CGFloat = ContentWidth.slotJobPopover
    ) {
        self.width = width
        self.waitReason = waitReason
        self.sessionName = sessionName
        self.id = id
        self.registry = registry
        self.source = source
        self.onOpenWindow = onOpenWindow
        self.onShowSession = onShowSession
        self.onOpenJob = onOpenJob
        self.onOpenReport = onOpenReport
    }

    public var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            actions
        }
        .frame(width: width, height: SlotJobPopoverMetrics.height)
        .onAppear {
            if model == nil { model = SlotJobWindowModel(id: id, registry: registry, source: source) }
            // Shown again after a disappear: the same model takes its lease back (`open` is a no-op while held).
            model?.open()
        }
        .onDisappear { model?.close() }
        .presentationCompactAdaptation(.popover)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("slot-job-popover")
    }

    @ViewBuilder private var content: some View {
        if let timeline = model?.timeline {
            SlotJobDetailView(
                timeline: timeline, children: model?.children ?? [], onOpenJob: onOpenJob, onOpenReport: onOpenReport,
                sessionName: sessionName, waitReason: waitReason)
        } else if model?.isHostMissing == true {
            ContentUnavailableView {
                Label(String(localized: "Host Unavailable", bundle: #bundle), systemImage: "network.slash")
            } description: {
                Text(verbatim: SlotJobWindowModel.hostMissingMessage)
            }
            .emptyStateFill()
            .accessibilityIdentifier("slot-job-host-missing")
        } else {
            Color.clear
        }
    }

    private var actions: some View {
        HStack(spacing: Spacing.m) {
            Spacer()
            if let onShowSession {
                Button(String(localized: "Show Session", bundle: #bundle), action: onShowSession)
                    .help(Text("Select this job's session", bundle: #bundle))
                    .accessibilityIdentifier("slot-job-show-session")
            }
            Button(String(localized: "Open in Window", bundle: #bundle), action: onOpenWindow)
                .help(Text("Keep this job's output and progress in its own window", bundle: #bundle))
                .accessibilityIdentifier("slot-job-open-window")
        }
        .controlSize(.small)
        .padding(Spacing.m)
    }
}

/// The job popover's height (its width is `ContentWidth.slotJobPopover`, less on a small screen): the job window's minimum plus the actions.
enum SlotJobPopoverMetrics {
    static let height: CGFloat = 460
}
