import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The top of Settings > Devices: remote access on or off, where it listens (This Mac only, or one address of the
/// local network / VPN, or all interfaces), the port, invitation-only, and Pair a device…. Every change goes through
/// `remote.configure` and shows in the status the daemon answers with; controls are disabled while one is in flight.
/// Only This Mac (`app.store`) is ever configured here.
struct RemoteAccessSection: View {
    @Environment(AppModel.self) private var app
    let flow: RemoteAccessFlow
    @State private var portText = ""
    @State private var portProblem: String?
    @State private var showsPairSheet = false
    /// Local network picked while there is no real address: the address picker shows (All interfaces is still a
    /// choice, never made for the person) and nothing is written until one is picked.
    @State private var wantsNetwork = false
    @FocusState private var portFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let model = currentModel
        let showsNetwork = model.reach == .network || wantsNetwork
        VStack(alignment: .leading, spacing: Spacing.m) {
            Toggle("Remote access", isOn: enabledBinding(model))
                .toggleStyle(.switch)
                .disabled(flow.inFlight || app.store.remoteStatus == nil)
                .accessibilityIdentifier("remote-toggle")
            statusBlock(model)
            if let notice = fullDiskAccessNotice { fullDiskAccessView(notice) }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.l, verticalSpacing: Spacing.m) {
                GridRow {
                    Text("Reach").gridColumnAlignment(.trailing)
                    Picker("Reach", selection: reachBinding(model)) {
                        Text("This Mac only").tag(RemoteAccessModel.Reach.thisMac)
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
            .disabled(flow.inFlight || app.store.remoteStatus == nil)
            Toggle("Only devices with an invitation can pair", isOn: invitationOnlyBinding(model))
                .disabled(flow.inFlight || app.store.remoteStatus == nil)
                .accessibilityIdentifier("invitation-only")
            HStack(alignment: .firstTextBaseline) {
                Button("Pair a device…") { showsPairSheet = true }
                    .disabled(!model.canPair || flow.inFlight)
                    .accessibilityIdentifier("pair-device")
                Text(model.pairHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pair-hint")
            }
        }
        .padding(Spacing.l)
        .task { await flow.loadInterfaces(store: app.store) }
        .task { await app.store.checkFullDiskAccess() }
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
                let store = app.store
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
        .sheet(isPresented: $showsPairSheet) { PairDeviceSheet() }
    }

    private var currentModel: RemoteAccessModel {
        RemoteAccessModel(
            status: app.store.remoteStatus, interfaces: flow.interfaces, interfacesFailed: flow.interfacesFailed,
            interfacesLoaded: flow.interfacesLoaded
        )
    }

    private var fullDiskAccessNotice: FullDiskAccessNotice? {
        let isConnected = if case .connected = app.store.connection { true } else { false }
        return FullDiskAccessNotice.make(
            fullDiskAccess: app.store.fullDiskAccess, isConnected: isConnected, hostName: "this Mac",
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
                    let store = app.store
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
        Binding(get: { model.isEnabled }, set: { apply(model.enableParams($0)) })
    }

    private func reachBinding(_ model: RemoteAccessModel) -> Binding<RemoteAccessModel.Reach> {
        Binding(get: { model.reach == .network || wantsNetwork ? .network : .thisMac }, set: { new in
            wantsNetwork = false
            guard new != model.reach else { return }
            if let params = model.reachParams(new) {
                apply(params)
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
            apply(params)
        })
    }

    private func invitationOnlyBinding(_ model: RemoteAccessModel) -> Binding<Bool> {
        Binding(get: { model.invitationOnly }, set: { apply(model.invitationOnlyParams($0)) })
    }

    private func apply(_ params: RemoteConfigureParams) {
        let store = app.store
        Task { await flow.apply(params, store: store) }
    }

    private func commitPort(_ model: RemoteAccessModel) {
        switch RemoteAccessModel.port(from: portText) {
        case .failure:
            portProblem = RemoteAccessModel.portMessage
        case .success(let port):
            portProblem = nil
            portText = String(port)
            guard String(port) != model.portText else { return }
            let store = app.store
            Task { await flow.commitPort(port, store: store) }
        }
    }
}
