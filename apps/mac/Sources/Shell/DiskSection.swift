import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The project's disk use (#805, ADR 0017), git projects only, beside the Worktree Pool: nothing is asked until the
/// person opens it (the daemon's cached answer, or a scan with progress), then volumes, checkouts biggest first, free
/// worktrees, "scanned <time>", Rescan and Reclaim… (the sheet: `SceneModel.diskReclaim`). Rules and wording: Client
/// `DiskUsageModel`, `DiskUsagePresentation`.
struct DiskSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    /// Made when the person opens the section; a new project or host starts closed.
    @State private var model: DiskUsageModel?

    var body: some View {
        Section {
            if let model {
                content(model)
            } else {
                LabeledContent("Usage") {
                    HStack(spacing: Spacing.m) {
                        Button("Show Disk Usage") { open() }
                            .accessibilityIdentifier("settings-disk-show")
                        EmptyScopeCell()
                    }
                }
            }
        } header: {
            Text("Disk")
        } footer: {
            Text("""
                Sizes are measured only when you ask. Reclaim deletes rebuildable data: ignored build output the project declares disposable, old VM test results, \
                free worktrees, simulator caches, VM images of other Xcodes.
                """)
        }
        .onChange(of: DiskSectionKey(project: project.id, host: host.ref)) { model = nil }
    }

    @ViewBuilder
    private func content(_ model: DiskUsageModel) -> some View {
        if let text = model.progressText {
            LabeledContent("Scanning") {
                HStack(spacing: Spacing.m) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: text)
                        .id(text)
                        .accessibilityIdentifier("settings-disk-progress")
                }
            }
        }
        if model.phase == .failed {
            LabeledContent("Scan Failed") {
                HStack(spacing: Spacing.m) {
                    Text(verbatim: model.failure.map { ErrorMessage.text(for: $0) } ?? "")
                        .foregroundStyle(Color.statusWaitingText)
                        .accessibilityIdentifier("settings-disk-error")
                    Button("Try Again") { rescan(model) }
                        .accessibilityIdentifier("settings-disk-retry")
                }
            }
        }
        if let usage = model.usage {
            let shown = DiskUsagePresentation(
                usage: usage, projectPath: project.path, rootSessionIDs: host.store.rootSessionIDs(in: project.id)
            ) {
                host.store.session($0)?.name
            }
            ForEach(shown.volumes) { volume in
                LabeledContent {
                    Text(verbatim: volume.text)
                        .foregroundStyle(volume.isLow ? Color.statusWaitingText : Color.primary)
                        .id(volume.text)
                        .accessibilityIdentifier("settings-disk-volume")
                } label: {
                    Label(volume.title, systemImage: volume.isLow ? "exclamationmark.triangle" : "internaldrive")
                }
            }
            if shown.isEmpty {
                Text("No checkouts to measure.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings-disk-empty")
            }
            ForEach(shown.checkouts) { checkout in
                LabeledContent {
                    // No `.combine` on the row: in a grouped Form it sent SwiftUI's label resolution into a loop (#805).
                    Text(verbatim: checkout.totalText)
                        .accessibilityIdentifier("settings-disk-checkout")
                        .id(checkout.totalText)
                } label: {
                    Text(verbatim: checkout.title)
                    Text(verbatim: checkout.detail)
                }
                .help(checkout.id)
            }
            ForEach(shown.vmImages) { image in
                LabeledContent {
                    Text(verbatim: image.totalText)
                        .accessibilityIdentifier("settings-disk-vm-image")
                        .id(image.totalText)
                } label: {
                    Text(verbatim: image.title)
                    Text(verbatim: image.detail)
                }
            }
            LabeledContent("Free Worktrees") {
                Text(verbatim: shown.freeSlotsText)
                    .id(shown.freeSlotsText)
                    .accessibilityIdentifier("settings-disk-free")
            }
            LabeledContent {
                HStack(spacing: Spacing.m) {
                    Button("Rescan") { rescan(model) }
                        .disabled(model.phase == .scanning)
                        .accessibilityIdentifier("settings-disk-rescan")
                    Button("Reclaim…") { reclaim(shown) }
                        .disabled(model.phase == .scanning)
                        .accessibilityIdentifier("settings-disk-reclaim")
                }
            } label: {
                Text("Total \(shown.totalText)")
                Text("Scanned \(shown.scannedAt, format: .relative(presentation: .named))")
                    .accessibilityIdentifier("settings-disk-scanned")
            }
        }
    }

    private func open() {
        let made = DiskUsageModel(projectID: project.id, store: host.store)
        model = made
        Task { await made.open() }
    }

    private func rescan(_ model: DiskUsageModel) {
        Task { await model.rescan() }
    }

    private func reclaim(_ shown: DiskUsagePresentation) {
        let usage = model
        scene.diskReclaim = DiskReclaimModel(projectID: project.id, store: host.store, titles: shown.titles) { [weak usage] in
            // The daemon dropped its cache: measure again.
            guard let usage else { return }
            Task { await usage.rescan() }
        }
    }
}

/// What a shown section belongs to: a change closes it.
private struct DiskSectionKey: Equatable {
    let project: ProjectID
    let host: HostRef
}
