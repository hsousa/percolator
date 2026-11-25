import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What Settings > Remote shows and writes: on or off, the networks it listens on (a checklist of Tailscale and this
/// Mac's networks, plus remembered ones and a hand-edited bind, #967; never loopback only: devices are never told a
/// loopback route), the port, who may pair, the header status and whether a device can be paired now. Pure: the pane
/// feeds it `DaemonStore.remoteStatus` and the interface list; the pair sheet adds the invitation's host key.
struct RemoteAccessModel: Equatable {
    /// The header's status line: how it reads (`level`), what it says, and the next step for a problem.
    struct Header: Equatable, Sendable {
        enum Level: Equatable, Sendable { case unknown, off, reachable, problem }
        let level: Level
        let text: String
        var detail: String?
    }

    /// "New devices can pair": `invitationOnly` true or false.
    enum NewDevicePolicy: Hashable, Sendable, CaseIterable {
        case invitationOnly, invitationOrApproval

        init(invitationOnly: Bool) { self = invitationOnly ? .invitationOnly : .invitationOrApproval }

        var invitationOnly: Bool { self == .invitationOnly }

        var title: String {
            switch self {
            case .invitationOnly: String(localized: "With an invitation only")
            case .invitationOrApproval: String(localized: "With an invitation or my approval")
            }
        }
    }

    /// One row of the Network checklist (#967): Tailscale, a network this Mac is on, a remembered one it isn't on, or the
    /// hand-edited `remote.bind` (`customRowID`). `id` is the `remote.networks` entry it writes.
    struct NetworkRow: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        /// The subnet (Tailscale: this Mac's address on it), or "Not connected".
        let detail: String
        let isOn: Bool
        let isConnected: Bool
        /// False for the only checked row: on with nowhere to listen is refused.
        let canToggle: Bool
    }

    enum PortError: Error, Equatable, Sendable { case notANumber, outOfRange }

    /// An edit of the listener. On a remote host the ones that can cut this connection off ask first.
    enum Change: Equatable, Sendable { case enable, disable, port, network, invitationOnly }

    /// Disable, port, networks and invitation-only can lock a remote session out; only on a remote host.
    static func needsConfirmation(_ change: Change, isRemoteHost: Bool) -> Bool {
        guard isRemoteHost else { return false }
        return switch change {
        case .enable: false
        case .disable, .port, .network, .invitationOnly: true
        }
    }

    /// Lockout-prone edits waiting for the confirmation dialog, oldest first (the dialog shows `current`). A second
    /// edit never drops the first (a typed port committed on blur, then a toggle click); a newer edit of the same kind
    /// replaces the queued one (it never applied).
    struct PendingEdits<Action: Equatable & Sendable>: Equatable, Sendable {
        struct Edit: Equatable, Sendable {
            let id: Int
            let change: Change
            let action: Action
        }

        private(set) var edits: [Edit] = []
        private var nextID = 0

        var current: Edit? { edits.first }

        mutating func ask(_ change: Change, _ action: Action) {
            nextID += 1
            let edit = Edit(id: nextID, change: change, action: action)
            if let index = edits.firstIndex(where: { $0.change == change }) {
                edits[index] = edit
            } else {
                edits.append(edit)
            }
        }

        /// Takes `id` out (confirmed, cancelled or dismissed); an id already gone changes nothing, so the dialog's
        /// dismissal after a button never drops the next edit.
        @discardableResult mutating func resolve(_ id: Int) -> Edit? {
            guard let index = edits.firstIndex(where: { $0.id == id }) else { return nil }
            return edits.remove(at: index)
        }
    }

    static func showsRemoteWarning(for ref: HostRef) -> Bool { ref != .local }

    /// Edits are refused while the host reconnects.
    static func canEdit(readOnly: Bool) -> Bool { !readOnly }

    static let remoteWarning = String(localized: """
        You are changing the remote access of the host you may be connected to. A wrong change can cut this \
        connection off, and only someone at that host can undo it.
        """)

    static func confirmTitle(for change: Change) -> String {
        switch change {
        case .enable: String(localized: "Turn on remote access?")
        case .disable: String(localized: "Turn off remote access?")
        case .port: String(localized: "Change the port?")
        case .network: String(localized: "Change where it listens?")
        case .invitationOnly: String(localized: "Change who can pair?")
        }
    }

    static func confirmMessage(for change: Change, hostName: String) -> String {
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = trimmed.isEmpty ? String(localized: "that host") : trimmed
        return switch change {
        case .enable: String(localized: "Remote access on \(host) turns on.")
        case .disable: String(localized: "Turning it off disconnects every device from \(host), this one included.")
        case .port: String(localized: "Devices connected to \(host) on the old port are disconnected, this one included.")
        case .network: String(localized: "Devices connected to \(host) are disconnected and must reconnect, this one included.")
        case .invitationOnly: String(localized: "This changes how devices pair with \(host). A wrong setting can lock this device out.")
        }
    }

    /// The pair button: usable, or disabled with the hint saying why.
    enum Pairing: Equatable, Sendable {
        case available
        case unavailable(String)
    }

    static let loopback = "127.0.0.1"
    static let customRowID = "custom-bind"
    static let customTitle = String(localized: "Custom")
    static let notConnectedText = String(localized: "Not connected")
    static let portMessage = String(localized: "Enter a port from 1 to 65535.")
    static let availableHint = String(localized: "Shows a QR code and a link that pair one device. Valid for 5 minutes.")
    static let offHint = String(localized: "Turn on remote access to pair a device.")
    static let unknownText = String(localized: "Remote access status unknown")
    static let offText = String(localized: "Off — no other device can connect.")
    static let unreachableText = String(localized: "Not reachable from other devices.")
    static let chooseNetworkText = String(localized: "Choose a network to listen on below.")
    static let notListeningText = String(localized: "Not listening yet.")
    static let checkAddressText = String(localized: "Check the networks and port below.")
    static let networkFooter = String(localized: """
        Devices on a checked network can connect. A remembered network is used again when this Mac rejoins it.
        """)
    static let newDevicesFooter = String(localized: """
        An invitation is the QR code or link Pair a Device… shows. With your approval, a device can also ask to pair \
        and you accept it on this Mac.
        """)
    static let notListeningHint = String(localized: "Remote access isn't listening yet. Check the networks and port.")
    static let unknownHint = String(localized: "Waiting for this Mac's remote access status.")
    static let noNetworkHint = String(localized: "No network found. Join Wi-Fi, connect Ethernet or start Tailscale.")
    static let interfacesFailedHint = String(localized: "Couldn't read this Mac's networks.")

    let status: RemoteStatus?
    let interfaces: [RemoteInterface]
    /// The host key (base64url): the one passed in, else the status's (`RemoteStatus.hostKey`, once a key exists),
    /// else an open invitation's.
    let hostKey: String?
    /// The last `remote.interfaces` call failed (the list is the last good one, or empty).
    let interfacesFailed: Bool
    /// A `remote.interfaces` call has answered (or failed): until then an empty list means "not loaded", not "none".
    let interfacesLoaded: Bool

    init(
        status: RemoteStatus?, interfaces: [RemoteInterface] = [], hostKey: String? = nil, interfacesFailed: Bool = false,
        interfacesLoaded: Bool = true
    ) {
        self.status = status
        self.interfaces = interfaces
        self.interfacesFailed = interfacesFailed
        self.interfacesLoaded = interfacesLoaded
        self.hostKey = hostKey ?? status?.hostKey ?? status?.invitation?.hostKey
    }

    // MARK: Status

    var isEnabled: Bool { status?.enabled ?? false }

    /// The header's status: off, reachable at its addresses, or the problem and what to do about it.
    var header: Header {
        guard let status else { return Header(level: .unknown, text: Self.unknownText) }
        guard status.enabled else { return Header(level: .off, text: Self.offText) }
        guard hasNetworkBind else { return Header(level: .problem, text: Self.unreachableText, detail: Self.chooseNetworkText) }
        // Up anywhere = reachable; addresses that failed are listed under it (`failureLines`).
        if !status.listening.isEmpty {
            return Header(level: .reachable, text: String(localized: "Reachable at \(status.listening.joined(separator: ", "))"))
        }
        if let failure = status.failure { return Header(level: .problem, text: failure, detail: Self.checkAddressText) }
        let text = failureLines.first.map { String(localized: "Not reachable: \($0)") } ?? Self.notListeningText
        return Header(level: .problem, text: text, detail: Self.checkAddressText)
    }

    /// Address and port show only while it is on (turning on with no address shows them too: the section's state).
    var showsNetwork: Bool { isEnabled }

    /// Remote shows a one-line pointer to General's Full Disk Access notice: This Mac only, while on and missing.
    static func showsFullDiskAccessPointer(isThisMac: Bool, isEnabled: Bool, notice: FullDiskAccessNotice?) -> Bool {
        isThisMac && isEnabled && notice != nil
    }

    /// "1 device connected" while the listener is up and someone is connected.
    var connectionsText: String? {
        guard let status, status.enabled, !status.listening.isEmpty, status.connections > 0 else { return nil }
        return status.connections == 1
            ? String(localized: "1 device connected")
            : String(localized: "\(status.connections) devices connected")
    }

    /// One line per bind address that could not be bound, "10.0.0.5: Address already in use", in address order.
    /// A message that already names its address ("cannot listen on 10.0.0.5:7420: …") is shown as it is.
    var failureLines: [String] {
        (status?.bindFailures ?? [:]).sorted { $0.key < $1.key }.map { $0.value.contains($0.key) ? $0.value : "\($0.key): \($0.value)" }
    }

    /// The line without a key (no host key yet, or an older daemon that doesn't report it).
    static let plainEncryptionText = String(localized: "Encrypted end to end")

    /// "Encrypted end to end · key 3f9a…d2e1" while the host key is known, else without the key.
    var encryptionText: String {
        guard let hostKey, let fingerprint = Self.fingerprint(hostKey: hostKey) else {
            return Self.plainEncryptionText
        }
        return String(localized: "Encrypted end to end · key \(fingerprint)")
    }

    /// The whole key for the line's tooltip, "Host key 3f9a 0c11 … d2e1" (hex in groups of four); nil without a key.
    var encryptionHelp: String? {
        guard let hostKey, Self.fingerprint(hostKey: hostKey) != nil, let data = Data(base64URL: hostKey) else { return nil }
        let hex = data.map { String(format: "%02x", $0) }.joined()
        let groups = stride(from: 0, to: hex.count, by: 4).map { start in
            let from = hex.index(hex.startIndex, offsetBy: start)
            return String(hex[from..<(hex.index(from, offsetBy: 4, limitedBy: hex.endIndex) ?? hex.endIndex)])
        }
        return String(localized: "Host key \(groups.joined(separator: " "))")
    }

    /// The pair sheet's line: the status's host key, falling back to the open invitation's when the status has none.
    static func pairSheetEncryptionText(status: RemoteStatus?, invitation: Invitation?) -> String {
        RemoteAccessModel(status: status, hostKey: status?.hostKey ?? invitation?.hostKey).encryptionText
    }

    /// The key's first two and last two bytes in hex, "3f9a…d2e1"; nil when it isn't a key.
    static func fingerprint(hostKey: String) -> String? {
        guard let data = Data(base64URL: hostKey), data.count >= 4 else { return nil }
        let hex = data.map { String(format: "%02x", $0) }
        return "\(hex[0])\(hex[1])…\(hex[hex.count - 2])\(hex[hex.count - 1])"
    }

    // MARK: Networks (#967)

    var bind: [String] { status?.bind ?? [] }
    /// The `remote.networks` entries: "tailscale" or a subnet.
    var networks: [String] { status?.networks ?? [] }

    /// Somewhere a device can reach it: a network, or a bind other than loopback. Loopback only (an older config) can't
    /// be reached by any device.
    var hasNetworkBind: Bool { !networks.isEmpty || !customBind.isEmpty }

    /// The hand-edited bind addresses a device could reach (loopback left out).
    private var customBind: [String] { bind.filter { !Self.isLoopback(address: $0) } }

    private static func isLoopback(address: String) -> Bool {
        address == "::1" || address.lowercased() == "localhost" || address.hasPrefix("127.")
    }

    private static func isLoopback(_ interface: RemoteInterface) -> Bool {
        interface.kind == .loopback || isLoopback(address: interface.address)
    }

    /// Bridges, VM and tunnel interfaces: never a network a device is on (Tailscale is matched by kind).
    private static let virtualPrefixes = [
        "bridge", "vmenet", "vmnet", "veth", "docker", "awdl", "llw", "anpi", "gif", "stf", "ap", "vnic", "feth", "utun",
    ]

    /// Interfaces that make a network row: real, not loopback or link-local, with a subnet (an older daemon sends none).
    private var networkInterfaces: [RemoteInterface] {
        interfaces.filter { interface in
            guard interface.kind != .tailscale, !Self.isLoopback(interface), interface.subnet != nil else { return false }
            let name = interface.name.lowercased()
            let address = interface.address.lowercased()
            return !Self.virtualPrefixes.contains(where: name.hasPrefix) && !address.hasPrefix("fe80") && !address.hasPrefix("169.254.")
        }
    }

    /// Tailscale (while this Mac has it or it is checked), this Mac's networks once per subnet, the checked ones it isn't
    /// on ("Not connected"), then the hand-edited bind.
    var networkRows: [NetworkRow] {
        var rows: [(id: String, title: String, detail: String, isConnected: Bool)] = []
        let tailscale = interfaces.filter { $0.kind == .tailscale }
        if !tailscale.isEmpty || networks.contains(RemoteNetwork.tailscale) {
            let detail = tailscale.isEmpty ? Self.notConnectedText : tailscale.map(\.address).joined(separator: ", ")
            rows.append((RemoteNetwork.tailscale, String(localized: "Tailscale"), detail, !tailscale.isEmpty))
        }
        for interface in networkInterfaces {
            guard let subnet = interface.subnet, !rows.contains(where: { $0.id == subnet }) else { continue }
            rows.append((subnet, interface.label, subnet, true))
        }
        for network in networks where !rows.contains(where: { $0.id == network }) {
            let connected = interfaces.contains { RemoteNetwork.contains(network, address: $0.address) }
            rows.append((network, network, connected ? network : Self.notConnectedText, connected))
        }
        if !customBind.isEmpty {
            rows.append((Self.customRowID, Self.customTitle, customBind.joined(separator: ", "), true))
        }
        let checked = rows.filter { isOn($0.id) }.count
        return rows.map { row in
            let on = isOn(row.id)
            return NetworkRow(
                id: row.id, title: row.title, detail: row.detail, isOn: on, isConnected: row.isConnected,
                canToggle: !(on && checked == 1 && isEnabled)
            )
        }
    }

    private func isOn(_ id: String) -> Bool { id == Self.customRowID ? !customBind.isEmpty : networks.contains(id) }

    /// Checking or unchecking a row; nil when it already is so or there is no such row. The custom row only turns off
    /// (clearing `remote.bind`).
    func networkParams(_ id: String, on: Bool) -> RemoteConfigureParams? {
        guard isOn(id) != on, networkRows.contains(where: { $0.id == id }) else { return nil }
        if id == Self.customRowID { return on ? nil : RemoteConfigureParams(bind: []) }
        return RemoteConfigureParams(networks: on ? networks + [id] : networks.filter { $0 != id })
    }

    /// Why there is no network to check, once the list was read; nil when there is one.
    var networksHint: String? {
        guard networkRows.isEmpty, interfacesLoaded || interfacesFailed else { return nil }
        return interfacesFailed ? Self.interfacesFailedHint : Self.noNetworkHint
    }

    // MARK: Writes

    /// Just the switch: with nothing configured the daemon turns on with Tailscale and this Mac's current networks, and
    /// refuses when there are none (#967).
    func enableParams(_ on: Bool) -> RemoteConfigureParams { RemoteConfigureParams(enabled: on) }

    /// Turning on would listen on every network (a saved any-address bind: an older config or a hand edit). The daemon
    /// refuses that without `allInterfaces`, so the switch asks: Listen on Every Network or Use My Networks.
    var asksBeforeListeningEverywhere: Bool {
        status.map { !$0.enabled } == true && bind.contains(where: RemoteNetwork.isEveryInterface)
    }

    /// Listen on Every Network: on, the saved bind confirmed.
    var everyNetworkParams: RemoteConfigureParams { RemoteConfigureParams(enabled: true, allInterfaces: true) }

    /// Use My Networks: drop the any-address (and loopback, which no device reaches), then turn on; with nothing left the
    /// daemon picks Tailscale and the current networks (it refuses an empty bind sent with `enabled`, hence two steps).
    var myNetworksSteps: [RemoteConfigureParams] {
        [RemoteConfigureParams(bind: customBind.filter { !RemoteNetwork.isEveryInterface($0) }), RemoteConfigureParams(enabled: true)]
    }

    static let everyNetworkTitle = String(localized: "Listen on every network?")
    static let everyNetworkMessage = String(localized: """
        Remote access was set to listen on every network this Mac joins, including public Wi-Fi. Use your networks \
        instead (Tailscale and the networks this Mac is on now), or confirm every network.
        """)

    func invitationOnlyParams(_ on: Bool) -> RemoteConfigureParams { RemoteConfigureParams(invitationOnly: on) }

    var invitationOnly: Bool { status?.invitationOnly ?? false }

    // MARK: Port

    /// 1-65535; nothing else is sent to the daemon.
    static func port(from text: String) -> Result<UInt16, PortError> {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .failure(.notANumber) }
        guard let value = UInt16(trimmed), value >= 1 else { return .failure(.outOfRange) }
        return .success(value)
    }

    var portText: String { status?.port.map(String.init) ?? "" }

    // MARK: Pairing

    var pairing: Pairing {
        guard let status else { return .unavailable(Self.unknownHint) }
        guard status.enabled else { return .unavailable(Self.offHint) }
        guard !status.listening.isEmpty else { return .unavailable(Self.notListeningHint) }
        guard hasNetworkBind else { return .unavailable(Self.chooseNetworkText) }
        return .available
    }

    var canPair: Bool { pairing == .available }

    var pairHint: String {
        switch pairing {
        case .available: Self.availableHint
        case .unavailable(let hint): hint
        }
    }
}

/// Applies the section's changes through `remote.configure`, one at a time; a refusal becomes `errorMessage` (the
/// pane's alert) and leaves the status as it was.
@MainActor @Observable
final class RemoteAccessFlow {
    private(set) var inFlight = false
    private(set) var errorMessage: String?
    private(set) var interfaces: [RemoteInterface] = []
    /// The last `loadInterfaces` failed; shown as a hint, the list stays the last good one.
    private(set) var interfacesFailed = false
    /// A `loadInterfaces` has answered or failed at least once (until then an empty list is "loading").
    private(set) var interfacesLoaded = false
    /// How often `monitor` re-reads the interfaces while the pane is visible.
    let refreshInterval: Duration

    init(refreshInterval: Duration = .seconds(3)) { self.refreshInterval = refreshInterval }
    /// A port typed while another change was in flight: applied once that one ends (the latest typed wins).
    private(set) var queuedPort: UInt16?

    func dismissError() { errorMessage = nil }

    /// One change at a time: a second `apply` while one is in flight is dropped (the controls are disabled then).
    func apply(_ params: RemoteConfigureParams, store: DaemonStore) async {
        await apply(steps: [params], store: store)
    }

    /// Several changes as one edit, in order; a refusal stops the rest.
    func apply(steps: [RemoteConfigureParams], store: DaemonStore) async {
        guard !inFlight else { return }
        inFlight = true
        do {
            for params in steps { try await store.configureRemote(params) }
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
        inFlight = false
        if let port = queuedPort {
            queuedPort = nil
            if port != store.remoteStatus?.port { await apply(RemoteConfigureParams(port: port), store: store) }
        }
    }

    /// A typed port: written now, or queued behind the change in flight so the edit isn't lost.
    func commitPort(_ port: UInt16, store: DaemonStore) async {
        guard !inFlight else {
            queuedPort = port
            return
        }
        await apply(RemoteConfigureParams(port: port), store: store)
    }

    /// This Mac's networks to offer; a failure keeps the last list and says so.
    func loadInterfaces(store: DaemonStore) async {
        do {
            interfaces = try await store.loadInterfaces()
            interfacesFailed = false
        } catch {
            interfacesFailed = true
        }
        interfacesLoaded = true
    }

    /// Re-reads the interfaces every `refreshInterval` until cancelled (the pane's `.task`, so it ends when the pane
    /// disappears): addresses change outside the daemon. The status is not polled: the daemon pushes it
    /// (`remote.status`), and `DaemonStore.remoteStatus` follows. Only while it is still unknown (the pane's first read
    /// or the connect-time one failed or timed out, and nothing was pushed since) does a tick read it again.
    /// Skipped while a configure is in flight.
    func monitor(store: DaemonStore) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: refreshInterval) } catch { return }
            guard !inFlight else { continue }
            if store.remoteStatus == nil { try? await store.refreshRemote() }
            await loadInterfaces(store: store)
        }
    }
}
