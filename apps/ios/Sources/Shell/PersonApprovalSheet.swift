import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Presents the shown host's oldest pending person approval (#482, #1141, ADR 0005) over the scene, as the Mac's armed
/// `PersonApprovalSheet`: PercolatorUI `PersonApprovalPresentation` picks it (active scene, nothing else up, a presented
/// one stays until it resolves), by its OWN `.sheet(item:)`; `PersonApprovalScenes` (app-wide) gives each request to one
/// active scene and tells `IOSNotifications` what is on screen. Like site prompts, a request waits while the window
/// presents anything else (`WindowPresentationProbe`), and is notified once that lasts (`PersonApprovalScenes.eligible`).
/// Wins over a site prompt (`blocksSitePrompt`). A paired phone is always the person: `unverified` never holds on iOS.
struct PersonApprovalPresenter: ViewModifier {
    let host: HostConnection?
    /// The scene is the active one.
    let active: Bool
    /// Nothing else is up (Settings, pairing, the palette, an alert).
    let eligible: Bool
    let sceneID: UUID
    let scenes: PersonApprovalScenes

    @State private var current: String?
    /// The presented request's model (one per request: it arms again on each appearance). Unobserved: made in the
    /// binding's getter, during the update.
    @State private var models = Models()
    @State private var probe = WindowPresentationProbe()
    /// The window presents nothing (last look while a request waited; false until looked).
    @State private var windowFree = false
    /// The window has presented something else for `PersonApprovalScenes.busyGrace` while a request waited.
    @State private var windowBusy = false

    /// A disconnected host's list is stale until the next Welcome replays it: none then.
    static func pending(_ host: HostConnection?) -> [PersonApprovalRequest] {
        guard let store = host?.store, case .connected = store.connection else { return [] }
        return store.pendingPersonApprovals
    }

    /// Whether a site prompt waits for this scene's person approval (presented, or chosen next).
    static func blocksSitePrompt(
        host: HostConnection?, active: Bool, eligible: Bool, sceneID: UUID, scenes: PersonApprovalScenes
    ) -> Bool {
        guard let host else { return false }
        return scenes.blocksSitePrompt(
            scene: sceneID, pending: pending(host), active: active, eligible: eligible, unverified: host.store.isUnverified)
    }

    func body(content: Content) -> some View {
        content
            .background(WindowPresentationProbe.Anchor(probe: probe))
            .sheet(item: presented) { model in
                PersonApprovalSheet(model: model)
            }
            .onChange(of: report, initial: true) { sendReport() }
            // A claim needs the scene's report (whichever action runs first). Another scene that claimed it in the same
            // pass wins; this one then chooses again without it.
            .onChange(of: choice, initial: true) { _, id in
                sendReport()
                current = scenes.claim(id, by: sceneID) ? id : nil
            }
            .onDisappear { scenes.update(sceneID, host: nil, active: false, eligible: false) }
            .task(id: waiting) { await watchWindow() }
    }

    private var choice: String? { choose(free: windowFree) }

    /// A request would be presented but for what the window presents: look until it is free.
    private var waiting: Bool { current == nil && choose(free: true) != nil }

    private func choose(free: Bool) -> String? {
        guard let host else { return nil }
        return PersonApprovalPresentation.choose(
            pending: Self.pending(host), current: current, active: active, eligible: eligible && free,
            elsewhere: scenes.presented(besides: sceneID), unverified: host.store.isUnverified)
    }

    private struct Report: Equatable {
        let host: HostRef?
        let active: Bool
        let eligible: Bool
    }

    /// What `IOSNotifications` reads (`PersonApprovalNotices.visibleHosts`): eligible unless something else stays up.
    private var report: Report { Report(host: host?.ref, active: active, eligible: eligible && !windowBusy) }

    private func sendReport() {
        let report = report
        scenes.update(sceneID, host: report.host, active: report.active, eligible: report.eligible)
    }

    /// Nothing tells a view that another one's presentation ended, so look twice a second while a request waits.
    private func watchWindow() async {
        guard waiting else {
            windowFree = false
            windowBusy = false
            return
        }
        var busySince: Date?
        while !Task.isCancelled {
            let now = Date()
            let presents = probe.windowPresents
            busySince = presents ? busySince ?? now : nil
            windowFree = !presents
            windowBusy = !PersonApprovalScenes.eligible(true, busySince: busySince, now: now)
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The presented request's model while it is pending; the sheet can't be swiped away, so a set to nil is a resolve.
    private var presented: Binding<PersonApprovalSheetModel?> {
        Binding(get: {
            guard let current, let host, let request = Self.pending(host).first(where: { $0.id == current }) else { return nil }
            if let model = models.model, model.request.id == request.id { return model }
            let store = host.store
            let made = PersonApprovalSheetModel(request: request, hostName: host.name) { id, allow in
                try await store.answerPersonApproval(id, allow: allow)
            }
            models.model = made
            return made
        }, set: { _ in })
    }

    @MainActor private final class Models {
        var model: PersonApprovalSheetModel?
    }
}

extension View {
    func personApprovals(
        host: HostConnection?, active: Bool, eligible: Bool, sceneID: UUID, scenes: PersonApprovalScenes
    ) -> some View {
        modifier(PersonApprovalPresenter(host: host, active: active, eligible: eligible, sceneID: sceneID, scenes: scenes))
    }
}

/// One person approval (the Mac's `PersonApprovalSheet`, same words and ids): Deny or Allow Once, never "always". The
/// buttons arm a second after each appearance; Deny is the default action (a hardware Return denies). It can't be
/// swiped away: only an answer, or the request resolving elsewhere, closes it.
struct PersonApprovalSheet: View {
    let model: PersonApprovalSheetModel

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
        .accessibilityIdentifier("person-approval-sheet")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            if let hostLine = model.hostLine {
                Text(verbatim: hostLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("person-approval-host")
            }
            Text(verbatim: model.title)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("person-approval-summary")
            Text(verbatim: model.originLine)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityIdentifier("person-approval-origin")
            Text(verbatim: PersonApprovalSheetModel.warningLine)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.notThePerson {
                Text(verbatim: PersonApprovalSheetModel.notThePersonLine)
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("person-approval-error")
            } else if model.answerFailed {
                Text("Couldn't send your answer. Try again.")
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .accessibilityIdentifier("person-approval-error")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func buttons(canAct: Bool, armed: Bool) -> some View {
        VStack(spacing: Spacing.m) {
            Button(role: .destructive) { send(allow: false) } label: {
                Text("Deny").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("person-approval-deny")
            Button { send(allow: true) } label: {
                Text("Allow Once").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("person-approval-allow")
            ZStack {
                if model.isWorking { ProgressView() }
                Text("Check the request before you choose.")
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

    private func send(allow: Bool) {
        Task { await model.answer(allow: allow) }
    }
}
