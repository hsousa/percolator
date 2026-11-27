import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Build queue > UI tests in a VM (#1045): what the host lacks, the setup job and every golden image, each
/// deletable. "Not available" when the host's daemon has no `xcslot` to ask. Ids `vm-image-*`.
struct VMImageSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var confirmingSetUp = false
    @State private var deleting: VMImagePresentation.Image?
    @State private var unavailable = false

    var body: some View {
        let shown = VMImagePresentation(state: host.store.vmImage)
        Section {
            if unavailable, host.store.vmImage == nil {
                Text("Not available on this host.").foregroundStyle(.secondary)
                    .accessibilityIdentifier("vm-image-unavailable")
            } else {
                status(shown)
                if let failure = shown.failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                        .accessibilityIdentifier("vm-image-failure")
                }
                ForEach(shown.images) { image in row(image) }
            }
        } header: {
            HStack {
                Text("UI tests in a VM")
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Check Tart and the images again")
                    .accessibilityIdentifier("vm-image-refresh")
            }
        } footer: {
            Text("With Tart and an image for the host's Xcode, Mac UI tests run in a VM instead of on its screen.")
        }
        // Again once the host's queue is live (a read before or during a disconnect failed).
        .task(id: host.slots.isLive) { await refresh() }
        .confirmationDialog("Set up the UI-test VM?", isPresented: $confirmingSetUp) {
            Button("Set Up") { act { try await $0.setUpVMImage() } }
                .disabled(readOnly)
        } message: {
            Text(verbatim: VMImagePresentation.setUpWarning)
        }
        .confirmationDialog(
            "Delete this VM image?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { image in
            Button("Delete", role: .destructive) { act { try await $0.deleteVMImage(build: image.build) } }
                .disabled(readOnly)
        } message: { image in
            Text("\(image.name) (\(image.size)) is shared by every project on this host. Setting it up again downloads about 60 GB.")
        }
    }

    @ViewBuilder private func status(_ shown: VMImagePresentation) -> some View {
        switch shown.status {
        case .checking:
            statusText(Text("Checking…"))
        case .unknown:
            statusText(Text("Couldn't tell whether this host can run UI tests in a VM."))
        case .tartMissing:
            statusText(Text("Tart isn't installed on this host. Run this in a terminal there, then refresh:"))
            LabeledContent {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(VMImagePresentation.installCommand, forType: .string)
                }
                .accessibilityIdentifier("vm-image-copy-install")
            } label: {
                Text(verbatim: VMImagePresentation.installCommand).monospaced().textSelection(.enabled)
            }
        case .noImage(let build):
            LabeledContent {
                Button("Set Up…") { confirmingSetUp = true }
                    .disabled(readOnly)
                    .accessibilityIdentifier("vm-image-set-up")
            } label: {
                statusText(Text("No image for Xcode \(build)"))
            }
        case .settingUp(let step, let percent):
            LabeledContent {
                Button("Cancel") { act { try await $0.cancelVMImageSetup() } }
                    .disabled(readOnly)
                    .accessibilityIdentifier("vm-image-cancel")
            } label: {
                statusText(Text("Setting up…"))
                if let step { Text(verbatim: step).lineLimit(2).truncationMode(.middle) }
                if let percent {
                    ProgressView(value: Double(percent), total: 100) { EmptyView() } currentValueLabel: {
                        Text(Double(percent) / 100, format: .percent)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        case .ready(let name):
            statusText(Text("Ready: \(name)"))
        }
    }

    private func statusText(_ text: Text) -> some View {
        text.accessibilityIdentifier("vm-image-status")
    }

    private func row(_ image: VMImagePresentation.Image) -> some View {
        LabeledContent {
            Button("Delete…") { deleting = image }
                .disabled(readOnly)
                .accessibilityIdentifier("vm-image-delete-\(image.build)")
        } label: {
            Text(verbatim: image.title)
            Text(verbatim: image.detail)
        }
    }

    private func refresh() async {
        do {
            try await host.store.refreshVMImage()
            unavailable = false
        } catch let error as ProtocolError where error.code == .invalidRequest {
            unavailable = true
        } catch {
            // Not connected: the read repeats once the host is back.
            unavailable = false
        }
    }

    private func act(_ action: @escaping @MainActor (DaemonStore) async throws -> Void) {
        let store = host.store
        let editor = editor
        guard !readOnly else { return }
        Task {
            do { try await action(store) } catch { editor.refuse(ErrorMessage.text(for: error), resetControls: false) }
        }
    }
}
