import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A job's window (#707): `SlotJobDetailView` over the job's shared timeline on its host, followed while the window is
/// shown. The model is per host scope: when the host's scope is replaced (its URL changed) or goes (host removed) the
/// window lets go of the old one and follows through the new scope, or shows the unavailable state. Parent and child
/// links open their own windows (`AppModel.openSlotJob`); a hang/stall report on This Mac reveals in Finder (a remote's
/// path is only shown).
struct SlotJobWindow: View {
    let id: SlotJobWindowID
    @Environment(AppModel.self) private var app
    @State private var model: SlotJobWindowModel?
    @State private var shown = false

    /// The scope the model follows through (nil: no such host).
    private var scopeKey: ObjectIdentifier? { app.scope(for: id.host).map(ObjectIdentifier.init) }

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .onAppear {
            shown = true
            if model == nil { model = makeModel() }
            // Shown again after a disappear: the same model takes its lease back (`open` is a no-op while held).
            model?.open()
        }
        .onDisappear {
            shown = false
            model?.close()
        }
        .onChange(of: scopeKey) {
            model?.close()
            model = makeModel()
            if shown { model?.open() }
        }
    }

    private func makeModel() -> SlotJobWindowModel {
        let scope = app.scope(for: id.host)
        return SlotJobWindowModel(id: id, registry: scope?.slotTimelines, source: { [weak store = scope?.store] in store?.client })
    }

    @ViewBuilder private func content(_ model: SlotJobWindowModel) -> some View {
        if let timeline = model.timeline {
            SlotJobDetailView(
                timeline: timeline, children: model.children,
                onOpenJob: { [app, host = id.host] job in app.openSlotJob(SlotJobWindowID(host: host, jobID: job)) },
                onOpenReport: id.host == .local && !app.options.isUITesting ? { path in Self.reveal(path) } : nil,
                sessionName: { [store = app.scope(for: id.host)?.store] in store?.session($0)?.name },
                waitReason: { [slots = app.scope(for: id.host)?.slots, job = id.jobID] in
                    slots.flatMap { SlotWaitReason.of(jobID: job, in: $0.snapshot) }
                }
            )
            .navigationTitle(model.title)
            .navigationSubtitle(Text(verbatim: id.jobID))
        } else {
            ContentUnavailableView(
                "Host Unavailable", systemImage: "network.slash", description: Text(SlotJobWindowModel.hostMissingMessage))
                .emptyStateFill()
                .accessibilityIdentifier("slot-job-host-missing")
                .navigationTitle(id.jobID)
        }
    }

    /// Shows the report in Finder; never opens it (it's whatever file xcslot named). Also the job popover's.
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
