import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// Presents the shown host's site prompts (#321, #559) over the scene: PercolatorUI `BrowserApprovalPresentation` picks
/// the request (oldest of the session the scene shows; a presented one stays until it resolves), `BrowserApprovalModels`
/// keeps its model while it is up. Other scenes and sessions rely on the notification. A request waits while the window
/// presents anything else (a child view's popover, alert, dialog or share sheet: UIKit would refuse a second modal and
/// the prompt would stay unseen), checked by `WindowPresentationProbe` while one waits.
struct BrowserApprovalPresenter: ViewModifier {
    /// The host the scene shows.
    let host: HostConnection?
    /// The session the scene shows while it is the active one (nil: inactive, none, or the host's state shown).
    let viewing: SessionID?
    /// Nothing else is up (Settings, pairing, the palette, an alert).
    let eligible: Bool

    @State private var current: String?
    @State private var models = BrowserApprovalModels()
    @State private var probe = WindowPresentationProbe()
    /// The window presents nothing (last look while a request waited; false until looked).
    @State private var windowFree = false

    func body(content: Content) -> some View {
        content
            .background(WindowPresentationProbe.Anchor(probe: probe))
            .sheet(item: presented) { model in
                BrowserApprovalSheet(model: model)
            }
            .onChange(of: choice, initial: true) { _, id in current = id }
            .task(id: waiting) { await watchWindow() }
    }

    private var choice: String? { choose(free: windowFree) }

    /// A request would be presented but for what the window presents: look until it is free.
    private var waiting: Bool { current == nil && choose(free: true) != nil }

    private func choose(free: Bool) -> String? {
        guard let store = host?.store else { return nil }
        return BrowserApprovalPresentation.choose(
            pending: store.pendingBrowserApprovals, current: current, viewing: viewing, eligible: eligible && free,
            unverified: store.isUnverified)
    }

    /// Nothing tells a view that another one's presentation ended, so look twice a second while a request waits.
    private func watchWindow() async {
        guard waiting else {
            windowFree = false
            return
        }
        while !Task.isCancelled {
            windowFree = !probe.windowPresents
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The presented request's model while it is pending; the sheet can't be swiped away, so a set to nil is a resolve.
    private var presented: Binding<BrowserApprovalSheetModel?> {
        Binding(get: {
            guard let current, let host, let request = host.store.pendingBrowserApprovals.first(where: { $0.id == current })
            else { return nil }
            let store = host.store
            return models.model(for: request) {
                BrowserApprovalSheetModel(
                    request: request, sessionName: store.session(request.sessionID)?.name ?? String(localized: "This session"),
                    hostName: host.name
                ) { id, answer in try await store.answerBrowserApproval(id, answer) }
            }
        }, set: { _ in })
    }
}

/// Whether the window the presenter sits in presents anything (its controllers' `presentedViewController`).
@MainActor final class WindowPresentationProbe {
    fileprivate weak var view: UIView?

    var windowPresents: Bool {
        guard let root = view?.window?.rootViewController else { return true }
        return Self.presents(root)
    }

    private static func presents(_ controller: UIViewController) -> Bool {
        controller.presentedViewController != nil || controller.children.contains(where: presents)
    }

    struct Anchor: UIViewRepresentable {
        let probe: WindowPresentationProbe

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            probe.view = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) { probe.view = view }
    }
}

extension View {
    /// The approval sheets' content insets (site prompts, person approvals): clear of the sheet's rounded corners and the
    /// grabber, which a plain `Spacing.xl` all round wasn't (the first line sat on the corner's curve).
    func approvalSheetInsets() -> some View {
        padding(.horizontal, Spacing.xxl)
            .padding(.top, Spacing.xxl + Spacing.m)
            .padding(.bottom, Spacing.xl)
    }

    func browserApprovals(host: HostConnection?, viewing: SessionID?, eligible: Bool) -> some View {
        modifier(BrowserApprovalPresenter(host: host, viewing: viewing, eligible: eligible))
    }
}

/// One site prompt (the Mac's `BrowserApprovalSheet`, same words and ids): Deny, Allow for this session / program, and
/// the agent's remembered Allow. The buttons arm a second after each appearance; Deny is the default action (a hardware
/// Return denies). It can't be swiped away: only an answer, or the request resolving elsewhere, closes it.
struct BrowserApprovalSheet: View {
    let model: BrowserApprovalSheetModel

    var body: some View {
        // Twice a second: the buttons arm by the clock.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let canAct = model.canAct(now: context.date)
            let armed = model.isArmed(now: context.date)
            VStack(spacing: Spacing.l) {
                ScrollView { details }
                    .scrollBounceBehavior(.basedOnSize)
                buttons(canAct: canAct, armed: armed)
            }
            .approvalSheetInsets()
        }
        // Every presentation arms again.
        .onAppear { model.markShown() }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-approval-sheet")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(verbatim: model.title)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let askerLine = model.askerLine {
                Text(verbatim: askerLine)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser-approval-asker")
            }
            if let url = model.request.url {
                Text(verbatim: url)
                    .font(.callout.monospaced())
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("browser-approval-url")
            }
            Text(verbatim: model.consentLine)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("browser-approval-consent")
            // The Mac's hover help on the allow-once button: what it grants and for how long.
            Text(verbatim: model.allowOnceHelp)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("browser-approval-allow-once-help")
            if model.showsFirstGrantNote {
                Text(verbatim: BrowserApprovalSheetModel.firstGrantLine)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser-approval-first-grant")
            }
            if model.notThePerson {
                Text(verbatim: PersonVerification.refusal)
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser-approval-error")
            } else if model.answerFailed {
                Text("Couldn't send your answer. Try again.")
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .accessibilityIdentifier("browser-approval-error")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func buttons(canAct: Bool, armed: Bool) -> some View {
        VStack(spacing: Spacing.m) {
            Button(role: .destructive) { send(.deny) } label: {
                Text("Deny").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("browser-approval-deny")
            Button { send(.allowOnce) } label: {
                Text(verbatim: model.allowOnceTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("browser-approval-allow-once")
            if model.offersRememberedAllow {
                Button { send(.allow) } label: {
                    Text("Allow").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("browser-approval-allow")
            }
            ZStack {
                if model.isWorking { ProgressView() }
                Text("Check the site before you choose.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    // Kept in the layout, so nothing moves once the buttons arm.
                    .opacity(armed ? 0 : 1)
                    .accessibilityHidden(armed)
            }
        }
        .controlSize(.large)
        .disabled(!canAct)
    }

    private func send(_ answer: BrowserApprovalAnswer) {
        Task { await model.answer(answer) }
    }
}
