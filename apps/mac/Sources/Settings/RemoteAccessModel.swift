import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What Settings > Remote shows and writes: on or off, the address it listens on (one of the local network / VPN, or
/// all interfaces; never loopback only, #964: devices are never told a loopback route), the port, who may pair, the
/// header status and whether a device can be paired now. Pure: the pane feeds it `DaemonStore.remoteStatus` and the
/// interface list; the pair sheet adds the invitation's host key.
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

    /// One entry of the address picker: what it is bound to (`bind`) and whether that is a wildcard.
    struct AddressOption: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let bind: [String]
        let allInterfaces: Bool
    }

    enum PortError: Error, Equatable, Sendable { case notANumber, outOfRange }

    /// An edit of the listener. On a remote host the ones that can cut this connection off ask first.
    enum Change: Equatable, Sendable { case enable, disable, port, address, invitationOnly }

    /// Disable, port, address (reach included) and invitation-only can lock a remote session out; only on a remote host.
    static func needsConfirmation(_ change: Change, isRemoteHost: Bool) -> Bool {
        guard isRemoteHost else { return false }
        return switch change {
        case .enable: false
        case .disable, .port, .address, .invitationOnly: true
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
        case .address: String(localized: "Change where it listens?")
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
        case .address: String(localized: "Devices connected to \(host) on the old address are disconnected, this one included.")
        case .invitationOnly: String(localized: "This changes how devices pair with \(host). A wrong setting can lock this device out.")
        }
    }

    /// The pair button: usable, or disabled with the hint saying why.
    enum Pairing: Equatable, Sendable {
        case available
        case unavailable(String)
    }

    static let loopback = "127.0.0.1"
    static let allInterfacesAddress = "0.0.0.0"
    static let allInterfacesWarning = String(localized: """
        All Networks: every network this Mac is on can reach it, public Wi-Fi included. Pairing still needs a \
        one-time invitation or your approval.
        """)
    static let portMessage = String(localized: "Enter a port from 1 to 65535.")
    static let availableHint = String(localized: "Shows a QR code and a link that pair one device. Valid for 5 minutes.")
    static let offHint = String(localized: "Turn on remote access to pair a device.")
    static let unknownText = String(localized: "Remote access status unknown")
    static let offText = String(localized: "Off — no other device can connect.")
    static let unreachableText = String(localized: "Not reachable from other devices.")
    static let chooseAddressText = String(localized: "Choose an address to listen on below.")
    static let notListeningText = String(localized: "Not listening yet.")
    static let checkAddressText = String(localized: "Check the address and port below.")
    static let networkFooter = String(localized: "Devices must be on the same network or VPN (e.g. Tailscale) to connect.")
    static let newDevicesFooter = String(localized: """
        An invitation is the QR code or link Pair a Device… shows. With your approval, a device can also ask to pair \
        and you accept it on this Mac.
        """)
    static let notListeningHint = String(localized: "Remote access isn't listening yet. Check the address and port.")
    static let unknownHint = String(localized: "Waiting for this Mac's remote access status.")
    static let noAddressHint = String(localized: "No network address found. All Networks listens on every network.")
    static let interfacesFailedHint = String(localized: "Couldn't read this Mac's network addresses. All Networks listens on every network.")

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
        guard hasNetworkBind else { return Header(level: .problem, text: Self.unreachableText, detail: Self.chooseAddressText) }
        if let failure = status.failure { return Header(level: .problem, text: failure, detail: Self.checkAddressText) }
        guard !status.listening.isEmpty else {
            let text = failureLines.first.map { String(localized: "Not reachable: \($0)") } ?? Self.notListeningText
            return Header(level: .problem, text: text, detail: Self.checkAddressText)
        }
        return Header(level: .reachable, text: String(localized: "Reachable at \(status.listening.joined(separator: ", "))"))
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
    var failureLines: [String] {
        (status?.bindFailures ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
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

    // MARK: Reach

    var bind: [String] { status?.bind ?? [] }

    /// Some bind other than loopback: a device can reach it. Loopback only (an older config, or nothing configured yet)
    /// can't be reached by any device.
    var hasNetworkBind: Bool {
        let loopbacks: Set<String> = [Self.loopback, "::1", "localhost"]
        return !bind.allSatisfy { loopbacks.contains($0) }
    }

    private static func isWildcard(_ address: String) -> Bool {
        address == "0.0.0.0" || address == "::" || address.lowercased().hasPrefix("::ffff:0.0.0.0")
    }

    private static func isLoopback(_ interface: RemoteInterface) -> Bool {
        interface.kind == .loopback || interface.address == "::1" || interface.address.hasPrefix("127.")
    }

    static let allInterfacesOption = AddressOption(
        id: allInterfacesAddress, title: String(localized: "All Networks"), bind: [allInterfacesAddress], allInterfaces: true
    )

    private static let virtualPrefixes = [
        "bridge", "vmenet", "vmnet", "veth", "docker", "awdl", "llw", "anpi", "gif", "stf", "ap", "vnic", "feth", "utun",
    ]

    /// How good an address is as the default: 0 a private IPv4 on Tailscale / Wi-Fi / Ethernet, 1 any other IPv4, 2 a
    /// unique-local IPv6, 3 any other IPv6, 4 a link-local address, 5 a bridge or other virtual interface.
    static func rank(_ interface: RemoteInterface) -> Int {
        let name = interface.name.lowercased()
        if interface.kind != .tailscale, virtualPrefixes.contains(where: name.hasPrefix) { return 5 }
        let address = interface.address.lowercased()
        if address.contains(":") {
            if address.hasPrefix("fe80") { return 4 }
            return address.hasPrefix("fc") || address.hasPrefix("fd") ? 2 : 3
        }
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return 3 }
        if octets[0] == 169, octets[1] == 254 { return 4 }
        let isPrivate = octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 100 && (64...127).contains(octets[1]))
        return isPrivate && [.tailscale, .wifi, .ethernet].contains(interface.kind) ? 0 : 1
    }

    /// The non-loopback addresses (one entry per address, best default first) and "All interfaces", plus the configured bind when it is
    /// neither (a hand-edited config), so the picker always has a valid selection.
    var addressOptions: [AddressOption] {
        var seen: Set<String> = []
        let usable = interfaces.filter { !Self.isLoopback($0) && seen.insert($0.address).inserted }
        // Best first (stable), so the first option is the default the network reach picks.
        let ranked = usable.enumerated().sorted { (Self.rank($0.element), $0.offset) < (Self.rank($1.element), $1.offset) }
        var options = ranked.map(\.element).map {
            AddressOption(id: $0.address, title: "\($0.label) · \($0.address)", bind: [$0.address], allInterfaces: false)
        }
        options.append(Self.allInterfacesOption)
        if hasNetworkBind, !options.contains(where: { $0.bind == bind }) {
            options.insert(
                AddressOption(
                    id: bind.joined(separator: ","), title: bind.joined(separator: ", "), bind: bind,
                    allInterfaces: bind.contains(where: Self.isWildcard)
                ), at: 0
            )
        }
        return options
    }

    /// The picker's selection: the option matching the configured bind.
    var selectedAddressID: String? {
        guard hasNetworkBind else { return nil }
        return addressOptions.first { $0.bind == bind }?.id
    }

    /// Shown while the bind is a wildcard.
    var warning: String? {
        hasNetworkBind && bind.contains(where: Self.isWildcard) ? Self.allInterfacesWarning : nil
    }

    // MARK: Writes

    /// Off keeps the bind. On keeps a network bind, else listens on the best real address; nil when there is none:
    /// the section then asks for an address (`addressParams(id:enabling:)`), never picking All interfaces itself.
    func enableParams(_ on: Bool) -> RemoteConfigureParams? {
        guard on else { return RemoteConfigureParams(enabled: false) }
        if hasNetworkBind { return RemoteConfigureParams(enabled: true) }
        return bestAddress.map { RemoteConfigureParams(enabled: true, bind: [$0]) }
    }

    /// The first real (non-loopback, non-wildcard) address of the list, ranked (`rank`).
    var bestAddress: String? {
        addressOptions.first { !$0.allInterfaces && interfaces.contains(address: $0.id) }?.id
    }

    /// A real (non-loopback, non-wildcard) address the host could listen on.
    var hasNetworkAddress: Bool {
        interfaces.contains { !Self.isLoopback($0) && !Self.isWildcard($0.address) }
    }

    /// Why the network has no address to pick, with All interfaces still offered; nil when there is one.
    var networkAddressHint: String? {
        guard !hasNetworkAddress, interfacesLoaded || interfacesFailed else { return nil }
        return interfacesFailed ? Self.interfacesFailedHint : Self.noAddressHint
    }

    /// A pick of the address picker; a wildcard says so (the daemon refuses one that doesn't). `enabling`: the pick
    /// answers a switch turned on with no address, so it turns remote access on too.
    func addressParams(id: String, enabling: Bool = false) -> RemoteConfigureParams? {
        addressOptions.first { $0.id == id }.map {
            RemoteConfigureParams(enabled: enabling ? true : nil, bind: $0.bind, allInterfaces: $0.allInterfaces ? true : nil)
        }
    }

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
        guard hasNetworkBind else { return .unavailable(Self.chooseAddressText) }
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

private extension [RemoteInterface] {
    func contains(address: String) -> Bool { contains { $0.address == address } }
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
        guard !inFlight else { return }
        inFlight = true
        do {
            try await store.configureRemote(params)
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

    /// The addresses to offer; a failure keeps the last list (the picker still has All interfaces) and says so.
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
