import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Build queue > UI tests in a VM (#1045): what the host lacks, one row per installed Xcode with its image
/// (Set Up / Update / Cancel, a source after a failed registry pre-check: #1067), then images of no installed Xcode,
/// each deletable. Without the host's Xcode list (an older daemon, a failed read): the active Xcode's status and every
/// image. "Not available" when the host's daemon has no `xcslot` to ask. Ids `vm-image-*`.
struct VMImageSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    @Environment(\.hostPaneReadOnly) private var readOnly
    /// The setup to start once confirmed: each may download about 60 GB (an update too, when the image is gone).
    @State private var confirmingSetUp: SetUpRequest?
    @State private var deleting: VMImagePresentation.Image?
    @State private var unavailable = false
    @State private var xcodes: [XcodeInstall]?

    var body: some View {
        let shown = VMImagePresentation(state: host.store.vmImage, xcodes: xcodes)
        Section {
            if unavailable, host.store.vmImage == nil {
                Text("Not available on this host.").foregroundStyle(.secondary)
                    .accessibilityIdentifier("vm-image-unavailable")
            } else {
                if shown.showsStatus { status(shown) }
                if let failure = shown.failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                        .accessibilityIdentifier("vm-image-failure")
                }
                if let request = shown.unclaimedSourceRequest {
                    VMImageSourcePrompt(request: request, readOnly: readOnly) { confirmingSetUp = $0 }.id(request)
                }
                ForEach(shown.xcodeRows) { row in
                    VMImageXcodeRow(
                        row: row, readOnly: readOnly, confirm: { confirmingSetUp = $0 },
                        perform: { action in act(action) }, delete: { deleting = $0 })
                }
                ForEach(shown.usesXcodeRows ? shown.otherImages : shown.images) { image in self.row(image) }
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
        .confirmationDialog(
            confirmingSetUp?.update == true ? "Update the UI-test VM image?" : "Set up the UI-test VM?",
            isPresented: Binding(get: { confirmingSetUp != nil }, set: { if !$0 { confirmingSetUp = nil } }),
            presenting: confirmingSetUp
        ) { request in
            Button(request.update ? "Update" : "Set Up") {
                act { try await $0.setUpVMImage(xcode: request.xcode, source: request.source, update: request.update) }
            }
            .disabled(readOnly)
        } message: { _ in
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
                Button("Set Up…") { confirmingSetUp = SetUpRequest() }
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
            }
            .settingDetail {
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
        }
        .settingDetail { Text(verbatim: image.detail) }
    }

    private func refresh() async {
        // Concurrently: a slow Xcode list (Spotlight) never holds the status read.
        async let listed = InstalledXcodes.read(host.store)
        do {
            try await host.store.refreshVMImage()
            unavailable = false
        } catch let error as ProtocolError where error.code == .invalidRequest {
            unavailable = true
        } catch {
            // Not connected: the read repeats once the host is back.
            unavailable = false
        }
        if let listed = await listed { xcodes = listed }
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

/// A setup to confirm: nil `xcode` = the active one.
private struct SetUpRequest {
    var xcode: String?
    var source: String?
    var update = false
}

/// One installed Xcode's image row (#1067). Ids `vm-image-row-<build>` and its controls' `vm-image-<control>-<build>`.
private struct VMImageXcodeRow: View {
    let row: VMImagePresentation.XcodeRow
    let readOnly: Bool
    let confirm: (SetUpRequest) -> Void
    let perform: (@escaping @MainActor (DaemonStore) async throws -> Void) -> Void
    let delete: (VMImagePresentation.Image) -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: Spacing.s) {
                // Any image but the one being set up can go, even while another Xcode's setup runs.
                if let image = row.image, row.action != .cancel {
                    Button("Delete…") { delete(image) }
                        .disabled(readOnly)
                        .accessibilityIdentifier("vm-image-delete-\(row.build)")
                }
                actionButton
            }
        } label: {
            Text(verbatim: row.isDefault ? String(localized: "\(row.title) (default)") : row.title)
        }
        .settingDetail { detail }
        .accessibilityIdentifier("vm-image-row-\(row.build)")
        if let request = row.sourceRequest {
            VMImageSourcePrompt(request: request, readOnly: readOnly, confirm: confirm).id(request)
        }
    }

    @ViewBuilder private var detail: some View {
        switch row.state {
        case .missing: Text("No image")
        case .ready(let name): Text(verbatim: row.image.map { "\(name), \($0.size)" } ?? name)
        case .settingUp(let step, let percent):
            Text(verbatim: step ?? String(localized: "Setting up…")).lineLimit(2).truncationMode(.middle)
            if let percent {
                ProgressView(value: Double(percent), total: 100) { EmptyView() } currentValueLabel: {
                    Text(Double(percent) / 100, format: .percent)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    @ViewBuilder private var actionButton: some View {
        let build = row.build
        switch row.action {
        case .setUp:
            Button("Set Up…") { confirm(SetUpRequest(xcode: build)) }
                .disabled(readOnly).accessibilityIdentifier("vm-image-set-up-\(build)")
        case .update:
            Button("Update…") { confirm(SetUpRequest(xcode: build, update: true)) }
                .disabled(readOnly)
                .help("Checks the image and deletes those of Xcodes no longer installed")
                .accessibilityIdentifier("vm-image-update-\(build)")
        case .cancel:
            Button("Cancel") { perform { try await $0.cancelVMImageSetup() } }
                .disabled(readOnly).accessibilityIdentifier("vm-image-cancel-\(build)")
        case .retry, nil:
            EmptyView()
        }
    }
}

/// After a failed pre-check: the registry's tags, or a source typed in, and Retry… Keyed by the request (`.id`): a new
/// refusal starts from its own suggestion. Ids `vm-image-source-*-<build>`, `vm-image-retry-<build>`.
private struct VMImageSourcePrompt: View {
    let request: VMImagePresentation.SourceRequest
    let readOnly: Bool
    let confirm: (SetUpRequest) -> Void
    @State private var tag: String?
    @State private var typed = ""

    var body: some View {
        let picked = tag ?? request.suggestedTag
        let source = request.source(tag: picked, typed: typed)
        let build = request.xcode
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(verbatim: request.missingTag.map {
                String(localized: "The registry has no image tagged \($0). Pick another tag or name an image of this Xcode.")
            } ?? String(localized: "The registry has no image of this Xcode. Pick a tag or name an image of it."))
            .foregroundStyle(.secondary)
            if !request.tags.isEmpty {
                Picker("Tag", selection: Binding(get: { picked }, set: { tag = $0 })) {
                    Text("Choose a tag").tag(String?.none)
                    ForEach(request.tags, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
                }
                .disabled(!typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("vm-image-source-tag-\(build)")
            }
            HStack(spacing: Spacing.s) {
                TextField("Source", text: $typed, prompt: Text(verbatim: "\(request.repository):<tag>"))
                    .accessibilityIdentifier("vm-image-source-field-\(build)")
                Button("Retry…") {
                    guard let source else { return }
                    confirm(SetUpRequest(xcode: build, source: source))
                }
                .disabled(readOnly || source == nil)
                .accessibilityIdentifier("vm-image-retry-\(build)")
            }
        }
    }
}
