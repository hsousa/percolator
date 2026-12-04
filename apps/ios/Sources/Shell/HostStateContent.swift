import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A host that isn't connected, in place of its sessions: its state in the Mac's wording, the pairing code to compare
/// while it awaits approval, and the actions that can fix it (`HostStateModel.actions`): Retry, Re-trust…, Remove….
/// Edit is the Mac's only (no host editing on iOS yet).
struct HostStateContent: View {
    let host: HostConnection
    let hosts: HostsStore
    let state: HostStateModel
    let device: String

    @Environment(\.openURL) private var openURL
    @State private var confirmingRemove = false
    @State private var confirmingRetrust = false
    @State private var errorMessage: String?

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(state.title)
            } icon: {
                if state.showsProgress {
                    ProgressView()
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
                }
            }
        } description: {
            VStack(spacing: Spacing.m) {
                Text(state.detail(device: device))
                if let code = state.code {
                    Text(verbatim: code)
                        .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("host-pairing-code")
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.statusError)
                }
            }
        } actions: {
            ForEach(state.actions.filter { $0 != .edit }, id: \.self) { button($0) }
        }
        .emptyStateFill()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-state")
        .confirmationDialog("Remove \(host.name)?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { run { try await hosts.removeHost($0) } }
        } message: {
            Text("This \(device) forgets the host. Pairing again needs a new invitation.")
        }
        .confirmationDialog("Trust the new identity of \(host.name)?", isPresented: $confirmingRetrust, titleVisibility: .visible) {
            Button("Re-trust") { run { try await hosts.retrust($0) } }
        } message: {
            Text("Only if you know why its key changed (for example, Percolator was reinstalled there).")
        }
    }

    /// Opens the TestFlight app, where this app's updates are.
    private static let testFlight = URL(string: "itms-beta://")!

    @ViewBuilder
    private func button(_ action: HostStateModel.Action) -> some View {
        switch action {
        case .retry:
            Button("Retry") { Task { await hosts.reconnect(host.ref) } }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("host-state-retry")
        case .retrust:
            Button("Re-trust…") { confirmingRetrust = true }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("host-state-retrust")
        case .remove:
            Button("Remove…", role: .destructive) { confirmingRemove = true }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("host-state-remove")
        case .update:
            // TestFlight holds this app's updates (public TestFlight, ADR 0036).
            Button("Update in TestFlight") { openURL(Self.testFlight) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("host-state-update")
        case .edit:
            EmptyView()
        }
    }

    /// Runs `body` on the host's registry id; a refusal shows under the state.
    private func run(_ body: @escaping (String) async throws -> Void) {
        guard let id = host.remote?.id else { return }
        Task {
            do { try await body(id) } catch { errorMessage = ErrorMessage.text(for: error) }
        }
    }
}
