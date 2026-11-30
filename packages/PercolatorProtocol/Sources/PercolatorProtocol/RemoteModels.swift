import Foundation

/// A device paired with this Mac for remote access. `id` is file-name safe ("d-" + 8 hex).
public struct Device: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Base64 of the device's 32 raw Noise static public key bytes.
    public var publicKey: String
    public var addedAt: Date
    public var lastSeen: Date?
    /// Whether the device has a live adopted connection right now (nil from older daemons).
    public var connected: Bool?
    /// Set per connection by the daemon: this is the device asking (nil for local connections and older daemons).
    public var isCurrent: Bool?
    /// The client kind the device last connected as (91, #433): nil from older daemons, for a device not seen since,
    /// and for a kind this build doesn't know.
    public var kind: ClientKind?
    /// The device's push registration as others may see it (158, #1125): nil when it has none, and from older daemons;
    /// malformed decodes nil. Never the relay id or key: those stay in the daemon.
    public var push: DevicePush?

    public init(
        id: String, name: String, publicKey: String, addedAt: Date, lastSeen: Date? = nil, connected: Bool? = nil, isCurrent: Bool? = nil,
        kind: ClientKind? = nil, push: DevicePush? = nil
    ) {
        self.id = id
        self.name = name
        self.publicKey = publicKey
        self.addedAt = addedAt
        self.lastSeen = lastSeen
        self.connected = connected
        self.isCurrent = isCurrent
        self.kind = kind
        self.push = push
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, publicKey, addedAt, lastSeen, connected, isCurrent, kind, push
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        publicKey = try container.decode(String.self, forKey: .publicKey)
        addedAt = try container.decode(Date.self, forKey: .addedAt)
        lastSeen = try container.decodeIfPresent(Date.self, forKey: .lastSeen)
        connected = try container.decodeIfPresent(Bool.self, forKey: .connected)
        isCurrent = try container.decodeIfPresent(Bool.self, forKey: .isCurrent)
        kind = try? container.decodeIfPresent(ClientKind.self, forKey: .kind)
        push = (try? container.decodeIfPresent(DevicePush.self, forKey: .push)) ?? nil
    }
}

/// A pending pairing request shown to the person on the Mac.
public struct PairingInfo: Codable, Sendable, Equatable {
    public var id: String
    /// Six decimal digits, identical on both ends.
    public var code: String
    public var deviceName: String?
    public var expiresAt: Date
    /// Added in 96 (#524): too many prompts this hour, so clients show it without a notification. Nil = notify;
    /// omitted unless set; malformed decodes nil.
    public var quiet: Bool?

    public init(id: String, code: String, deviceName: String? = nil, expiresAt: Date, quiet: Bool? = nil) {
        self.id = id
        self.code = code
        self.deviceName = deviceName
        self.expiresAt = expiresAt
        self.quiet = quiet
    }

    private enum CodingKeys: String, CodingKey { case id, code, deviceName, expiresAt, quiet }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        code = try container.decode(String.self, forKey: .code)
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName)
        expiresAt = try container.decode(Date.self, forKey: .expiresAt)
        quiet = (try? container.decodeIfPresent(Bool.self, forKey: .quiet)) ?? nil
    }
}

public enum PairingOutcome: String, Codable, Sendable { case approved, denied, expired }

public struct PairingResult: Codable, Sendable, Equatable {
    public var id: String
    public var outcome: PairingOutcome

    public init(id: String, outcome: PairingOutcome) {
        self.id = id
        self.outcome = outcome
    }
}

public struct RemoteStatus: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// "host:port" actually bound.
    public var listening: [String]
    /// The last bind/listener failure, human readable.
    public var failure: String?
    /// Adopted remote connections.
    public var connections: Int
    /// The single pending pairing request, if a device is waiting for approval.
    public var pendingPairing: PairingInfo?
    /// The open invitation, if any; contains the secret: the daemon sends it only to the person (#514).
    public var invitation: Invitation?
    public var invitationOnly: Bool?
    /// The configured bind addresses (hosts, as in `config.json`).
    public var bind: [String]?
    /// The configured port.
    public var port: UInt16?
    /// Per bind address, why it could not be bound.
    public var bindFailures: [String: String]?
    /// The host's public Noise static key, base64URL (nil from older daemons or before the key exists). Public: remote
    /// devices may see it.
    public var hostKey: String?
    /// The configured allowed networks (`RemoteNetwork`: `tailscale` or a CIDR subnet); the daemon listens on this Mac's
    /// addresses inside them, plus `bind`. Malformed -> nil.
    public var networks: [String]?

    public init(
        enabled: Bool, listening: [String], failure: String? = nil, connections: Int, pendingPairing: PairingInfo? = nil,
        invitation: Invitation? = nil, invitationOnly: Bool? = nil, bind: [String]? = nil, port: UInt16? = nil,
        bindFailures: [String: String]? = nil, hostKey: String? = nil, networks: [String]? = nil
    ) {
        self.enabled = enabled
        self.listening = listening
        self.failure = failure
        self.connections = connections
        self.pendingPairing = pendingPairing
        self.invitation = invitation
        self.invitationOnly = invitationOnly
        self.bind = bind
        self.port = port
        self.bindFailures = bindFailures
        self.hostKey = hostKey
        self.networks = networks
    }

    enum CodingKeys: String, CodingKey {
        case enabled, listening, failure, connections, pendingPairing, invitation, invitationOnly, bind, port, bindFailures, hostKey, networks
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        listening = try container.decode([String].self, forKey: .listening)
        failure = try container.decodeIfPresent(String.self, forKey: .failure)
        connections = try container.decode(Int.self, forKey: .connections)
        pendingPairing = try container.decodeIfPresent(PairingInfo.self, forKey: .pendingPairing)
        invitation = try container.decodeIfPresent(Invitation.self, forKey: .invitation)
        invitationOnly = try container.decodeIfPresent(Bool.self, forKey: .invitationOnly)
        bind = try container.decodeIfPresent([String].self, forKey: .bind)
        port = try container.decodeIfPresent(UInt16.self, forKey: .port)
        bindFailures = try container.decodeIfPresent([String: String].self, forKey: .bindFailures)
        hostKey = try container.decodeIfPresent(String.self, forKey: .hostKey)
        networks = try? container.decodeIfPresent([String].self, forKey: .networks)
    }
}

/// `remote.configure`: every field is optional; only the ones present change.
public struct RemoteConfigureParams: Codable, Sendable, Equatable {
    public var enabled: Bool?
    public var bind: [String]?
    public var port: UInt16?
    public var invitationOnly: Bool?
    public var allInterfaces: Bool?
    /// Replaces the allowed networks (`RemoteNetwork.canonical` forms; the daemon refuses others). Strict: a malformed
    /// value fails the request, never reads as no change.
    public var networks: [String]?

    public init(
        enabled: Bool? = nil, bind: [String]? = nil, port: UInt16? = nil, invitationOnly: Bool? = nil, allInterfaces: Bool? = nil,
        networks: [String]? = nil
    ) {
        self.enabled = enabled
        self.bind = bind
        self.port = port
        self.invitationOnly = invitationOnly
        self.allInterfaces = allInterfaces
        self.networks = networks
    }
}

public enum RemoteInterfaceKind: String, Codable, Sendable { case wifi, ethernet, tailscale, loopback, other }

/// A network interface address this Mac could listen on.
public struct RemoteInterface: Codable, Sendable, Equatable {
    public var name: String
    public var address: String
    public var label: String
    public var kind: RemoteInterfaceKind
    /// The CIDR of the network this address is on (`RemoteNetwork.subnet`), what an allowed network names. Malformed -> nil.
    public var subnet: String?

    public init(name: String, address: String, label: String, kind: RemoteInterfaceKind, subnet: String? = nil) {
        self.name = name
        self.address = address
        self.label = label
        self.kind = kind
        self.subnet = subnet
    }

    enum CodingKeys: String, CodingKey { case name, address, label, kind, subnet }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        address = try container.decode(String.self, forKey: .address)
        label = try container.decode(String.self, forKey: .label)
        kind = try container.decode(RemoteInterfaceKind.self, forKey: .kind)
        subnet = try? container.decodeIfPresent(String.self, forKey: .subnet)
    }
}
