import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Remote access: remote access on or off, where it listens (This Mac only, or one address of the
/// local network / VPN, or all interfaces), the port, invitation-only, and Pair a device…. Every change goes through
/// `remote.configure` and shows in the status the daemon answers with; controls are disabled while one is in flight.
/// Acts on the picked host (`host.store`); a remote host shows a warning and asks before an edit that can cut this connection off.
struct RemoteAccessSection: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    let flow: RemoteAccessFlow
    @State private var portText = ""
    @State private var portProblem: String?
    @State private var showsPairSheet = false
    /// Local network picked while there is no real address: the address picker shows (All interfaces is still a
    /// choice, never made for the person) and nothing is written until one is picked.
    @State private var wantsNetwork = false
    /// Lockout-prone edits on a remote host waiting for the confirmation dialog (it shows the oldest).
    @State private var pending = RemoteAccessModel.PendingEdits<Action>()
    @FocusState private var portFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Action: Equatable, Sendable {
        case configure(RemoteConfigureParams)
        case port(UInt16)
    }

    private var isThisMac: Bool { host.ref == .local }
    private var controlsDisabled: Bool { flow.inFlight || host.store.remoteStatus == nil || !RemoteAccessModel.canEdit(readOnly: readOnly) }

    var body: some View {
        let model = currentModel
        let showsNetwork = model.reach == .network || wantsNetwork
        VStack(alignment: .leading, spacing: Spacing.m) {
            if RemoteAccessModel.showsRemoteWarning(for: host.ref) {
                Label(RemoteAccessModel.remoteWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.statusWaiting)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings-remote-warning")
            }
            Toggle("Remote access", isOn: enabledBinding(model))
                .toggleStyle(.switch)
                .disabled(controlsDisabled)
                .accessibilityIdentifier("remote-toggle")
            statusBlock(model)
            if let notice = fullDiskAccessNotice { fullDiskAccessView(notice) }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.l, verticalSpacing: Spacing.m) {
                GridRow {
                    Text("Reach").gridColumnAlignment(.trailing)
                    Picker("Reach", selection: reachBinding(model)) {
                        Text(isThisMac ? "This Mac only" : "This host only").tag(RemoteAccessModel.Reach.thisMac)
                        Text("Local network or VPN").tag(RemoteAccessModel.Reach.network)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("remote-mode")
                }
                if showsNetwork {
                    GridRow {
                        Text("Address").gridColumnAlignment(.trailing)
                        Picker("Address", selection: addressBinding(model)) {
                            if model.selectedAddressID == nil {
                                Text("Choose an address").tag(String?.none)
                            }
                            ForEach(model.addressOptions) { option in
                                Text(verbatim: option.title).tag(Optional(option.id))
                            }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("remote-address")
                    }
                    if let hint = model.networkAddressHint {
                        GridRow {
                            Color.clear.frame(width: 0, height: 0)
                            Text(hint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("remote-address-hint")
                        }
                    }
                    if let warning = model.warning {
                        GridRow {
                            Color.clear.frame(width: 0, height: 0)
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.statusWaiting)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                GridRow {
                    Text("Port").gridColumnAlignment(.trailing)
                    HStack {
                        TextField("Port", text: $portText)
                            .labelsHidden()
                            .frame(width: 80)
                            .focused($portFocused)
                            .onSubmit { commitPort(model) }
                            .accessibilityIdentifier("remote-port")
                        if let portProblem {
                            Text(portProblem).font(.caption).foregroundStyle(.statusError)
                                .accessibilityIdentifier("remote-port-error")
                        }
                    }
                }
            }
            .disabled(controlsDisabled)
            Toggle("Only devices with an invitation can pair", isOn: invitationOnlyBinding(model))
                .disabled(controlsDisabled)
                .accessibilityIdentifier("invitation-only")
            HStack(alignment: .firstTextBaseline) {
                Button("Pair a device…") { showsPairSheet = true }
                    .disabled(!model.canPair || flow.inFlight || readOnly)
                    .accessibilityIdentifier("pair-device")
                Text(model.pairHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pair-hint")
            }
        }
        .padding(Spacing.l)
        .task { await flow.loadInterfaces(store: host.store) }
        .task { if isThisMac { await host.store.checkFullDiskAccess() } }
        .onAppear { portText = model.portText }
        .onChange(of: model.portText) { _, new in
            // The status changed (a change from elsewhere, or ours): a complaint about the typed text is stale.
            portProblem = nil
            if !portFocused { portText = new }
        }
        .onChange(of: model.reach) { _, new in
            if new == .network { wantsNetwork = false }
        }
        .onChange(of: showsNetwork) { _, shows in
            // The list was read when the pane appeared: read it again as the picker comes up.
            if shows {
                let store = host.store
                Task { await flow.loadInterfaces(store: store) }
            }
        }
        .onChange(of: portFocused) { _, focused in
            if !focused { commitPort(currentModel) }
        }
        .onChange(of: flow.inFlight) { _, inFlight in
            // A refused port leaves the status as it was: show that port again, unless another edit is waiting.
            if !inFlight, !portFocused, flow.queuedPort == nil { portText = currentModel.portText }
        }
        .sheet(isPresented: $showsPairSheet) { PairDeviceSheet(host: host) }
        .confirmationDialog(
            pending.current.map { RemoteAccessModel.confirmTitle(for: $0.change) } ?? "", isPresented: confirmBinding,
            presenting: pending.current
        ) { edit in
            Button("Change", role: .destructive) { confirm(edit) }
                .accessibilityIdentifier("remote-confirm")
            Button("Cancel", role: .cancel) { cancel(edit) }
                .accessibilityIdentifier("remote-confirm-cancel")
        } message: { edit in
            Text(RemoteAccessModel.confirmMessage(for: edit.change, hostName: host.connection.name))
        }
    }

    private var currentModel: RemoteAccessModel {
        RemoteAccessModel(
            status: host.store.remoteStatus, interfaces: flow.interfaces, interfacesFailed: flow.interfacesFailed,
            interfacesLoaded: flow.interfacesLoaded
        )
    }

    /// Only This Mac's daemon: the permission is granted to this app, a remote host's is its own business.
    private var fullDiskAccessNotice: FullDiskAccessNotice? {
        guard isThisMac else { return nil }
        let isConnected = if case .connected = host.store.connection { true } else { false }
        return FullDiskAccessNotice.make(
            fullDiskAccess: host.store.fullDiskAccess, isConnected: isConnected, hostName: "this Mac",
            appName: FullDiskAccessNotice.thisAppName
        )
    }

    private func fullDiskAccessView(_ notice: FullDiskAccessNotice) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Label(notice.title, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.statusWaiting)
            Text(notice.steps)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Full Disk Access Settings") { NSWorkspace.shared.open(FullDiskAccessNotice.settingsURL) }
                    .accessibilityIdentifier("remote-fda-open")
                Button("Check Again") {
                    let store = host.store
                    Task { await store.checkFullDiskAccess() }
                }
                .accessibilityIdentifier("remote-fda-recheck")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remote-fda")
    }

    private func statusBlock(_ model: RemoteAccessModel) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Label(model.headline, systemImage: "antenna.radiowaves.left.and.right")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("remote-status")
            if let connections = model.connectionsText {
                // Pushed live (`remote.status`): the count rolls rather than jumping, and the line fades in and out.
                Text(connections)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .transition(.opacity)
            }
            if model.isEnabled {
                Label(model.encryptionText, systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("remote-key")
            }
            ForEach(model.failureLines, id: \.self) { line in
                Label(line, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.statusError)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.connectionsText)
    }

    // MARK: Bindings (a change applies at once and the status that comes back is what shows)

    private func enabledBinding(_ model: RemoteAccessModel) -> Binding<Bool> {
        Binding(get: { model.isEnabled }, set: { on in
            request(on ? .enable : .disable, .configure(model.enableParams(on)))
        })
    }

    private func reachBinding(_ model: RemoteAccessModel) -> Binding<RemoteAccessModel.Reach> {
        Binding(get: { model.reach == .network || wantsNetwork ? .network : .thisMac }, set: { new in
            wantsNetwork = false
            guard new != model.reach else { return }
            if let params = model.reachParams(new) {
                request(.address, .configure(params))
            } else {
                // No real address: show the picker (with its hint) instead of opening every interface.
                wantsNetwork = true
            }
        })
    }

    private func addressBinding(_ model: RemoteAccessModel) -> Binding<String?> {
        Binding(get: { model.selectedAddressID }, set: { id in
            guard let id, id != model.selectedAddressID, let params = model.addressParams(id: id) else { return }
            wantsNetwork = false
            request(.address, .configure(params))
        })
    }

    private func invitationOnlyBinding(_ model: RemoteAccessModel) -> Binding<Bool> {
        Binding(get: { model.invitationOnly }, set: { request(.invitationOnly, .configure(model.invitationOnlyParams($0))) })
    }

    /// Dismissing (Esc) cancels the edit shown; after a button the shown one is already resolved and this is a no-op.
    private var confirmBinding: Binding<Bool> {
        let shown = pending.current
        return Binding(get: { pending.current != nil }, set: { if !$0, let shown { cancel(shown) } })
    }

    /// Confirmed: applied unless the host went read-only while the dialog was up.
    private func confirm(_ edit: RemoteAccessModel.PendingEdits<Action>.Edit) {
        guard pending.resolve(edit.id) != nil else { return }
        guard RemoteAccessModel.canEdit(readOnly: readOnly) else {
            if edit.change == .port { portText = currentModel.portText }
            return
        }
        perform(edit.action)
    }

    private func cancel(_ edit: RemoteAccessModel.PendingEdits<Action>.Edit) {
        guard pending.resolve(edit.id) != nil else { return }
        // A cancelled port edit shows the real port again.
        if edit.change == .port { portText = currentModel.portText }
    }

    /// Runs an edit now, or asks first when it can cut a remote session off. A read-only host refuses it.
    private func request(_ change: RemoteAccessModel.Change, _ action: Action) {
        guard RemoteAccessModel.canEdit(readOnly: readOnly) else { return }
        if RemoteAccessModel.needsConfirmation(change, isRemoteHost: !isThisMac) {
            pending.ask(change, action)
        } else {
            perform(action)
        }
    }

    private func perform(_ action: Action) {
        let store = host.store
        switch action {
        case .configure(let params): Task { await flow.apply(params, store: store) }
        case .port(let port): Task { await flow.commitPort(port, store: store) }
        }
    }

    private func commitPort(_ model: RemoteAccessModel) {
        switch RemoteAccessModel.port(from: portText) {
        case .failure:
            portProblem = RemoteAccessModel.portMessage
        case .success(let port):
            portProblem = nil
            portText = String(port)
            guard String(port) != model.portText else { return }
            request(.port, .port(port))
        }
    }
}
