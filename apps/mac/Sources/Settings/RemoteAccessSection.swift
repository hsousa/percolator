import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Remote (#964): one grouped form, System Settings style. The header turns remote access on or off and says
/// what that means now (`RemoteAccessModel.header`); Devices lists the paired devices (Revoke…), who may pair and Pair
/// a Device…; Network (only while on) is the address and port. Every change goes through `remote.configure` and shows
/// in the status the daemon answers with; controls are disabled while one is in flight. Acts on the picked host
/// (`host.store`); a remote host shows a warning and asks before an edit that can cut this connection off.
struct RemoteAccessSection: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @Environment(AppModel.self) private var app
    let flow: RemoteAccessFlow
    @State private var portText = ""
    @State private var portProblem: String?
    @State private var showsPairSheet = false
    /// Lockout-prone edits on a remote host waiting for the confirmation dialog (it shows the oldest).
    @State private var pending = RemoteAccessModel.PendingEdits<Action>()
    /// The switch was turned on over a saved every-network bind: Listen on Every Network or Use My Networks.
    @State private var asksEveryNetwork = false
    @FocusState private var portFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Action: Equatable, Sendable {
        case configure(RemoteConfigureParams)
        case steps([RemoteConfigureParams])
        case port(UInt16)
    }

    private var isThisMac: Bool { host.ref == .local }
    private var controlsDisabled: Bool { flow.inFlight || host.store.remoteStatus == nil || !RemoteAccessModel.canEdit(readOnly: readOnly) }

    var body: some View {
        let model = currentModel
        Form {
            if RemoteAccessModel.showsRemoteWarning(for: host.ref) {
                Section {
                    Label(RemoteAccessModel.remoteWarning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.statusWaiting)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("settings-remote-warning")
                }
            }
            Section { header(model) }
            HostNameSection(host: host)
            if RemoteAccessModel.showsFullDiskAccessPointer(isThisMac: isThisMac, isEnabled: model.isEnabled, notice: fullDiskAccessNotice) {
                fullDiskAccessPointer
            }
            RemoteDevicesSection(host: host, model: model, pairDisabled: !model.canPair || flow.inFlight || readOnly) {
                showsPairSheet = true
            } policy: {
                newDevicePicker(model)
            }
            PushAwaySection(host: host)
            if model.showsNetwork { networkSection(model) }
        }
        .formStyle(.grouped)
        // The Network section comes and goes with the switch, and its rows with the networks (pushed status).
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.showsNetwork)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.networkRows)
        .task { await flow.loadInterfaces(store: host.store) }
        .task { if isThisMac { await host.store.checkFullDiskAccess() } }
        .onAppear { portText = model.portText }
        .onChange(of: model.portText) { _, new in
            // The status changed (a change from elsewhere, or ours): a complaint about the typed text is stale.
            portProblem = nil
            if !portFocused { portText = new }
        }
        .onChange(of: model.showsNetwork) { _, shows in
            // The list was read when the pane appeared: read it again as the checklist comes up.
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
        .alert(RemoteAccessModel.everyNetworkTitle, isPresented: $asksEveryNetwork) {
            Button("Use My Networks") { request(.enable, .steps(currentModel.myNetworksSteps)) }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("remote-every-network-mine")
            Button("Listen on Every Network", role: .destructive) { request(.enable, .configure(currentModel.everyNetworkParams)) }
                .accessibilityIdentifier("remote-every-network-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("remote-every-network-cancel")
        } message: {
            Text(RemoteAccessModel.everyNetworkMessage)
        }
    }

    private var currentModel: RemoteAccessModel {
        RemoteAccessModel(
            status: host.store.remoteStatus, interfaces: flow.interfaces, interfacesFailed: flow.interfacesFailed,
            interfacesLoaded: flow.interfacesLoaded
        )
    }

    // MARK: Header

    private var title: String {
        isThisMac
            ? String(localized: "Use this Mac from other devices")
            : String(localized: "Use \(host.connection.name) from other devices")
    }

    private static let summary = String(localized: """
        Lets your iPhone, iPad or another Mac run sessions here over your local network or a VPN. Each device pairs \
        once; everything is encrypted end to end.
        """)

    private func header(_ model: RemoteAccessModel) -> some View {
        let header = model.header
        return HStack(alignment: .top, spacing: Spacing.m) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Self.tint(header.level), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: title).font(.headline)
                if header.level == .off || header.level == .unknown {
                    Text(Self.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                statusLine(header)
                if let detail = header.detail {
                    statusRow(nil, detail, font: .caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("remote-status-detail")
                }
                if header.level == .reachable {
                    // A listener up on some addresses while others failed: name the failed ones.
                    ForEach(model.failureLines, id: \.self) { line in
                        statusRow("exclamationmark.triangle.fill", line, font: .caption)
                            .foregroundStyle(.statusWaiting)
                            .transition(.opacity)
                    }
                }
                if let connections = model.connectionsText {
                    // Pushed live (`remote.status`): the count rolls rather than jumping, and the line fades in and out.
                    statusRow(nil, connections, font: .caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .transition(.opacity)
                }
                if model.isEnabled {
                    statusRow("lock.fill", model.encryptionText, font: .caption)
                        .foregroundStyle(.secondary)
                        .help(model.encryptionHelp ?? "")
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("remote-key")
                        .transition(.opacity)
                }
            }
            Spacer(minLength: Spacing.m)
            Toggle(String(localized: "Remote access"), isOn: enabledBinding(model))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(controlsDisabled)
                .accessibilityIdentifier("remote-toggle")
        }
        .padding(.vertical, Spacing.xs)
        // Status changes arrive pushed (`remote.status`): lines fade in and out, the tile's colour and text cross-fade.
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.connectionsText)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: header)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.failureLines)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.isEnabled)
    }

    /// Width of the status lines' icon column: the dot, warning and lock line up, and every line's text starts at one edge.
    private static let iconColumn: CGFloat = 14

    /// One status line: a symbol (or an empty slot) in the icon column, then the text, wrapping under itself.
    private func statusRow(_ symbol: String?, _ text: String, font: Font, symbolStyle: AnyShapeStyle? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(symbolStyle ?? AnyShapeStyle(.foreground))
                } else {
                    Text(verbatim: " ")
                }
            }
            .frame(width: Self.iconColumn)
            .accessibilityHidden(true)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(font)
    }

    private func statusLine(_ header: RemoteAccessModel.Header) -> some View {
        let symbol = header.level == .problem ? "exclamationmark.triangle.fill" : "circle.fill"
        let dot: AnyShapeStyle? = switch header.level {
        case .reachable: AnyShapeStyle(.green)
        case .off, .unknown: AnyShapeStyle(.quaternary)
        case .problem: nil
        }
        return statusRow(symbol, header.text, font: .callout, symbolStyle: dot)
            .imageScale(header.level == .problem ? .medium : .small)
            .foregroundStyle(header.level == .problem ? AnyShapeStyle(.statusWaiting) : AnyShapeStyle(.secondary))
            .contentTransition(.opacity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("remote-status")
    }

    private static func tint(_ level: RemoteAccessModel.Header.Level) -> AnyShapeStyle {
        switch level {
        case .reachable: AnyShapeStyle(.tint)
        case .problem: AnyShapeStyle(.statusWaiting)
        case .off, .unknown: AnyShapeStyle(.gray)
        }
    }

    // MARK: Full Disk Access

    /// Only This Mac's daemon: the permission is granted to this app, a remote host's is its own business.
    private var fullDiskAccessNotice: FullDiskAccessNotice? {
        guard isThisMac else { return nil }
        let isConnected = if case .connected = host.store.connection { true } else { false }
        return FullDiskAccessNotice.make(
            fullDiskAccess: host.store.fullDiskAccess, isConnected: isConnected, hostName: "this Mac",
            appName: FullDiskAccessNotice.thisAppName
        )
    }

    /// The full notice is General's; here one row says why it matters remotely and goes there.
    private var fullDiskAccessPointer: some View {
        Section {
            LabeledContent {
                Button("Fix in General…") { app.settingsTab = .general }
                    .accessibilityIdentifier("remote-fda-open-general")
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(FullDiskAccessNotice.titleText)
                        Text(FullDiskAccessNotice.remoteReason).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("remote-fda")
        }
    }

    // MARK: Devices

    private func newDevicePicker(_ model: RemoteAccessModel) -> some View {
        Picker(String(localized: "New devices can pair"), selection: policyBinding(model)) {
            ForEach(RemoteAccessModel.NewDevicePolicy.allCases, id: \.self) { policy in
                Text(verbatim: policy.title).tag(policy)
            }
        }
        .pickerStyle(.menu)
        .disabled(controlsDisabled)
        .accessibilityIdentifier("invitation-only")
    }

    // MARK: Network

    private func networkSection(_ model: RemoteAccessModel) -> some View {
        Section {
            ForEach(model.networkRows) { row in
                Toggle(isOn: networkBinding(model, row: row)) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(verbatim: row.title)
                        Text(verbatim: row.detail)
                            .font(.caption)
                            .foregroundStyle(row.isConnected ? AnyShapeStyle(.secondary) : AnyShapeStyle(.statusWaiting))
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(controlsDisabled || !row.canToggle)
                .accessibilityIdentifier("remote-network-\(row.id)")
            }
            if let hint = model.networksHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("remote-networks-hint")
            }
            LabeledContent(String(localized: "Port")) {
                VStack(alignment: .trailing, spacing: Spacing.xs) {
                    TextField(String(localized: "Port"), text: $portText)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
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
            .disabled(controlsDisabled)
        } header: {
            Text("Network")
        } footer: {
            Text(RemoteAccessModel.networkFooter)
        }
    }

    // MARK: Bindings (a change applies at once and the status that comes back is what shows)

    private func enabledBinding(_ model: RemoteAccessModel) -> Binding<Bool> {
        Binding(get: { model.isEnabled }, set: { on in
            guard on != model.isEnabled else { return }
            if on, model.asksBeforeListeningEverywhere {
                asksEveryNetwork = RemoteAccessModel.canEdit(readOnly: readOnly)
                return
            }
            request(on ? .enable : .disable, .configure(model.enableParams(on)))
        })
    }

    private func networkBinding(_ model: RemoteAccessModel, row: RemoteAccessModel.NetworkRow) -> Binding<Bool> {
        Binding(get: { row.isOn }, set: { on in
            guard let params = model.networkParams(row.id, on: on) else { return }
            request(.network, .configure(params))
        })
    }

    private func policyBinding(_ model: RemoteAccessModel) -> Binding<RemoteAccessModel.NewDevicePolicy> {
        Binding(get: { RemoteAccessModel.NewDevicePolicy(invitationOnly: model.invitationOnly) }, set: { policy in
            guard policy.invitationOnly != model.invitationOnly else { return }
            request(.invitationOnly, .configure(model.invitationOnlyParams(policy.invitationOnly)))
        })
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
        case .steps(let steps): Task { await flow.apply(steps: steps, store: store) }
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

/// Settings > Remote's Devices section: the devices paired with the picked host, each with Revoke… (a confirmation;
/// the current device says so), who may pair (`policy`), and Pair a Device… under it. `device.list` works with remote
/// access off, so devices stay revocable.
private struct RemoteDevicesSection<Policy: View>: View {
    let host: HostScope
    let model: RemoteAccessModel
    let pairDisabled: Bool
    let pair: () -> Void
    @ViewBuilder let policy: () -> Policy
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var flow = DeviceRevokeFlow()
    @State private var pushTests = PushTestModel()

    var body: some View {
        let devices = DevicesPaneModel(store: host.store)
        Section {
            if devices.isEmpty {
                Text(DevicesPaneModel.emptyText)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("devices-empty")
            } else {
                ForEach(devices.rows) { row in
                    // The details take the width; the buttons keep their size (they never wrap the details into
                    // one-word columns).
                    HStack(spacing: Spacing.m) {
                        DeviceRow(row: row)
                            .layoutPriority(1)
                        if row.push?.canTest == true {
                            DevicePushTestButton(row: row, model: pushTests, store: host.store, disabled: readOnly)
                        }
                        Button("Revoke…", role: .destructive) {
                            if let device = host.store.devices.first(where: { $0.id == row.id }) { flow.ask(device) }
                        }
                        .fixedSize()
                        .disabled(!DevicesPaneModel.canEdit(readOnly: readOnly))
                        .accessibilityIdentifier("device-revoke-\(row.id)")
                    }
                    .controlSize(.small)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(row.accessibilityID)
                }
            }
            policy()
        } header: {
            Text("Devices")
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                Text(model.canPair ? RemoteAccessModel.newDevicesFooter : model.pairHint)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pair-hint")
                Spacer()
                Button("Pair a Device…", action: pair)
                    .disabled(pairDisabled)
                    .accessibilityIdentifier("pair-device")
            }
        }
        .confirmationDialog(
            flow.pending.map(DevicesPaneModel.revokeTitle(for:)) ?? "", isPresented: confirmationBinding,
            presenting: flow.pending
        ) { device in
            Button("Revoke", role: .destructive) {
                // The host may have gone read-only (reconnecting) while the dialog was up.
                guard DevicesPaneModel.canEdit(readOnly: readOnly) else { return }
                let store = host.store
                Task { await flow.confirm(device, store: store) }
            }
            .accessibilityIdentifier("device-revoke-confirm")
            Button("Cancel", role: .cancel) { flow.cancel() }
        } message: { device in
            Text(DevicesPaneModel.revokeMessage(for: device))
        }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK") { flow.dismissError() }
        } message: {
            Text(flow.errorMessage ?? "")
        }
    }

    private var confirmationBinding: Binding<Bool> {
        Binding(get: { flow.pending != nil }, set: { if !$0 { flow.cancel() } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { flow.errorMessage != nil }, set: { if !$0 { flow.dismissError() } })
    }
}
