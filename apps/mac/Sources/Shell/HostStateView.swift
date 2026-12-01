import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A remote host that isn't connected: what is going on and what the person can do about it. `.full` (the detail
/// pane) has the buttons; `.compact` (the sidebar, in place of the project list) only says what is going on.
struct HostStateView: View {
    enum Style { case full, compact }

    let connection: HostConnection
    var style: Style = .full
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    /// Sparkle (main windows only; nil elsewhere).
    @Environment(Updater.self) private var updater: Updater?
    @State private var confirmingRemove = false
    @State private var confirmingRetrust = false
    @State private var errorMessage: String?

    var body: some View {
        let model = HostStateModel(connection)
        switch style {
        case .full: full(model)
        case .compact: compact(model)
        }
    }

    private func full(_ model: HostStateModel) -> some View {
        VStack(spacing: Spacing.l) {
            icon(model).font(.largeTitle)
            Text(model.title).font(.title2.weight(.semibold))
            Text(model.detail(device: "Mac"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: ContentWidth.statePanel)
            if let code = model.code {
                Text(verbatim: code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .accessibilityIdentifier("host-pairing-code")
                    .accessibilityValue(code)
            }
            HStack(spacing: Spacing.m) {
                ForEach(model.actions, id: \.self) { button($0) }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.statusError).font(.callout)
            }
        }
        .padding(Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-state")
        .confirmationDialog("Remove \(connection.name)?", isPresented: $confirmingRemove) {
            Button("Remove", role: .destructive) { remove() }
        } message: {
            Text("This Mac forgets the host. Adding it again pairs it again.")
        }
        .confirmationDialog("Trust the new identity of \(connection.name)?", isPresented: $confirmingRetrust) {
            Button("Re-trust") { retrust() }
        } message: {
            Text("Only if you know why its key changed (for example, Percolator was reinstalled there).")
        }
        .reportsPresentation("host-state-remove", isPresented: confirmingRemove)
        .reportsPresentation("host-state-retrust", isPresented: confirmingRetrust)
    }

    private func compact(_ model: HostStateModel) -> some View {
        VStack(spacing: Spacing.m) {
            icon(model).font(.title2)
            Text(model.title).font(.headline).multilineTextAlignment(.center)
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("host-state-sidebar")
    }

    @ViewBuilder
    private func icon(_ model: HostStateModel) -> some View {
        if model.showsProgress {
            ProgressView()
        } else {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
        }
    }

    @ViewBuilder
    private func button(_ action: HostStateModel.Action) -> some View {
        switch action {
        case .retry:
            Button("Retry") { Task { await app.hosts.reconnect(connection.ref) } }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("host-state-retry")
        case .edit:
            Button("Edit…") {
                app.hostToEdit = connection.ref
                openSettings()
            }
            .accessibilityIdentifier("host-state-edit")
        case .remove:
            Button("Remove…", role: .destructive) { confirmingRemove = true }
                .accessibilityIdentifier("host-state-remove")
        case .retrust:
            Button("Re-trust…") { confirmingRetrust = true }
                .accessibilityIdentifier("host-state-retrust")
        case .update:
            // No updater (Debug, UI tests): nothing to offer; the copy still says to update.
            if let updater, updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                    .accessibilityIdentifier("host-state-update")
            }
        }
    }

    private func remove() {
        guard let id = connection.remote?.id else { return }
        Task {
            do { try await app.hosts.removeHost(id) } catch { errorMessage = ErrorMessage.text(for: error) }
        }
    }

    private func retrust() {
        guard let id = connection.remote?.id else { return }
        Task {
            do { try await app.hosts.retrust(id) } catch { errorMessage = ErrorMessage.text(for: error) }
        }
    }
}
