import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Where a remote host stands, as the window shows it: nothing (connected), a warning that doesn't hide its content (a
/// host-id conflict), or a state that replaces its sessions (no stale sessions while it isn't connected).
enum HostStateModel: Equatable, Sendable {
    case none
    /// Not connected yet (`attempt` 0) or reconnecting with backoff after `attempt` failures.
    case offline(attempt: Int, name: String)
    /// The host doesn't know this device yet: the person approves `code` on the host's Mac.
    case awaitingApproval(code: String, name: String)
    case pairingDenied(name: String)
    case pairingExpired(name: String)
    /// The host's key isn't the pinned one: nothing connects until the person re-trusts it.
    case hostKeyChanged(name: String)
    case notAuthorized(name: String)
    /// Only an update on that host fixes it (this Mac can't replace a remote daemon).
    case versionMismatch(name: String)
    /// The host reported another pairing code than the one this Mac derived: nothing was pinned.
    case codeMismatch(name: String)
    /// Connected, but the host reports the same `HostID` as This Mac or another connected remote.
    case hostIDConflict(name: String)

    enum Action: Equatable, Sendable { case retry, edit, remove, retrust }

    /// `status` is the connection's report (`HostConnection.status`), `connection` its store's state: a `.connected`
    /// report whose store lost its link reads as offline.
    static func make(
        status: RemoteHostStatus, connection: DaemonStore.Connection, name: String, hostIDConflict: Bool = false
    ) -> HostStateModel {
        switch status {
        case .connected:
            guard case .connected = connection else { return .offline(attempt: attempt(connection), name: name) }
            return hostIDConflict ? .hostIDConflict(name: name) : .none
        case .connecting: return .offline(attempt: attempt(connection), name: name)
        case .awaitingPairing(let info): return .awaitingApproval(code: info.code, name: name)
        case .hostKeyChanged: return .hostKeyChanged(name: name)
        case .pairingDenied: return .pairingDenied(name: name)
        case .pairingExpired: return .pairingExpired(name: name)
        case .pairingCodeMismatch: return .codeMismatch(name: name)
        // A refused invitation: its token is gone, so Retry pairs the ordinary way.
        // `.deviceKeyUnusable`: only a client with a key record (iOS) reports it.
        case .notAuthorized, .invitationExpired, .invitationUsed, .invitationInvalid, .deviceKeyUnusable: return .notAuthorized(name: name)
        case .versionMismatch: return .versionMismatch(name: name)
        }
    }

    /// The state of `host`; This Mac never has one (`ConnectionBanner` speaks for it).
    @MainActor init(_ host: HostConnection) {
        guard host.ref != .local else {
            self = .none
            return
        }
        self = Self.make(
            status: host.status, connection: host.store.connection, name: host.name, hostIDConflict: host.hostIDConflict
        )
    }

    private static func attempt(_ connection: DaemonStore.Connection) -> Int {
        if case .reconnecting(let attempt) = connection { attempt } else { 0 }
    }

    /// A host that was connected and is trying again (not the first connect): a shown remote browser tab stays up and
    /// shows its own reconnecting state (`SceneModel.detail(keepsBrowserPage:)`).
    var isReconnecting: Bool {
        if case .offline(let attempt, _) = self { attempt > 0 } else { false }
    }

    /// Whether the window shows this instead of the host's projects and sessions.
    var replacesContent: Bool {
        switch self {
        case .none, .hostIDConflict: false
        default: true
        }
    }

    var actions: [Action] {
        switch self {
        case .none, .hostIDConflict: []
        case .offline, .pairingDenied, .pairingExpired, .notAuthorized, .codeMismatch: [.retry, .edit, .remove]
        case .awaitingApproval: [.edit, .remove]
        case .hostKeyChanged: [.retrust, .edit, .remove]
        case .versionMismatch: [.retry, .remove]
        }
    }

    /// Still trying by itself (a spinner rather than a warning).
    var showsProgress: Bool {
        switch self {
        case .offline, .awaitingApproval: true
        default: false
        }
    }

    /// The pairing code to compare with the host's screen.
    var code: String? {
        if case .awaitingApproval(let code, _) = self { code } else { nil }
    }

    var title: String {
        switch self {
        case .none: ""
        case .offline(let attempt, let name): attempt == 0 ? "Connecting to \(name)…" : "\(name) is offline"
        case .awaitingApproval: "Waiting for approval"
        case .pairingDenied: "Pairing denied"
        case .pairingExpired: "Pairing expired"
        case .hostKeyChanged: "Host identity changed"
        case .notAuthorized: "Not authorized"
        case .versionMismatch(let name): "Update Percolator on \(name)"
        case .codeMismatch: "Pairing codes didn't match"
        case .hostIDConflict: "Duplicate host id"
        }
    }

    var detail: String {
        switch self {
        case .none: ""
        case .offline(let attempt, let name):
            attempt == 0
                ? "Waiting for \(name) to answer."
                : "Reconnecting… (attempt \(attempt)). Retry to try again now."
        case .awaitingApproval(_, let name): "Approve on \(name). Both screens must show the same code:"
        case .pairingDenied(let name): "\(name) declined this Mac. Retry to ask again."
        case .pairingExpired(let name): "Nobody approved on \(name) in time. Retry to ask again."
        case .hostKeyChanged(let name):
            "\(name) presented another key than the one this Mac trusts: it may have been reinstalled, or another "
                + "machine may be answering. Re-trust it only if you know why it changed."
        case .notAuthorized(let name): "\(name) refused this Mac. Retry to pair again."
        case .versionMismatch(let name): "\(name) runs another version of Percolator, which only an update there fixes."
        case .codeMismatch(let name):
            "The code \(name) reported isn't the one this Mac showed: someone may be in the middle. "
                + "Nothing was trusted."
        case .hostIDConflict: "Another host reports the same host id; sessions may be confusing."
        }
    }
}

/// A remote host that isn't connected: what is going on and what the person can do about it. `.full` (the detail
/// pane) has the buttons; `.compact` (the sidebar, in place of the project list) only says what is going on.
struct HostStateView: View {
    enum Style { case full, compact }

    let connection: HostConnection
    var style: Style = .full
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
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
            Text(model.detail)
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
