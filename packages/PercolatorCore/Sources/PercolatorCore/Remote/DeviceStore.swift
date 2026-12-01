import Foundation
import OSLog
import PercolatorProtocol
internal import PercolatorStore

/// The devices paired with this Mac (daemon database).
actor DeviceStore {
    /// Its executor (#761): pairing, removal and touches write the database synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.devices"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private static let touchInterval: TimeInterval = 60
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "devices")

    /// nil without a database, or after a failed `load` (writing then would replace rows never read).
    private var database: DaemonDatabase?
    private let now: @Sendable () -> Date
    private var devices: [Device] = []
    /// Each device's push registration (#1125, ADR 0033), saved in its row; the key never leaves the daemon (listings
    /// carry `Device.push` = `PushRegistration.status` only).
    private var registrations: [String: PushRegistration] = [:]
    /// Each device's last push delivery (#1131), saved in its row; kept when the relay said the device is gone (shown
    /// unregistered), dropped with the registration on `push.unregister` and with the device.
    private var deliveries: [String: PushDelivery] = [:]
    private var lastSaved: [String: Date] = [:]
    /// Bumped by every change to `devices`, and by a change in which of them are connected (`listing(connected:)`).
    private(set) var revision = 0
    /// The connected device ids `listing(connected:)` saw last.
    private var lastConnected: Set<String> = []

    init(database: DaemonDatabase?, now: @Sendable @escaping () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    /// A row that doesn't check out is dropped. Devices that can't be read load empty (logged, nobody is paired) and the
    /// store stops writing.
    func load() {
        devices = []
        registrations = [:]
        deliveries = [:]
        lastSaved = [:]
        lastConnected = []
        revision += 1
        guard let database else { return }
        do {
            let decoder = PercolatorJSON.decoder()
            var seenKeys = Set<String>()
            // First wins: a later row with a repeated public key is dropped (ids are the table's key).
            var registrations: [String: PushRegistration] = [:]
            var deliveries: [String: PushDelivery] = [:]
            devices = try database.entities(.device).compactMap { row in
                guard let stored = try? decoder.decode(StoredDevice.self, from: row.json), stored.device.id == row.id,
                      PercolatorPaths.isSafeFileName(stored.device.id), seenKeys.insert(stored.device.publicKey).inserted else {
                    Self.logger.error("Dropping an unusable paired device row")
                    return nil
                }
                var device = stored.device
                // Live or derived state, never stored: a row that carries it (written by hand) doesn't bring it back.
                device.connected = nil
                device.push = nil
                registrations[device.id] = stored.push
                deliveries[device.id] = stored.delivery
                return device
            }
            self.registrations = registrations
            self.deliveries = deliveries
        } catch {
            Self.logger.error("The paired devices can't be read: \(String(describing: error), privacy: .public)")
            self.database = nil
        }
    }

    func all() -> [Device] { devices }

    /// The list with the revision it was read at, read in one actor turn (for `StateStore.setDevices`).
    func listing() -> (devices: [Device], revision: Int) { (devices.map(withPushStatus), revision) }

    /// `listing()` with each device's live `connected` flag set from `connected` (the ids with a live connection), read in
    /// the same actor turn, so a later call always reflects later connection state. A change in which paired devices are
    /// connected bumps `revision`, so `StateStore.setDevices` publishes it. The flag lives only in the copies returned:
    /// what is stored (and saved) never carries one. A plain read (`device.list`) records `lastConnected` and bumps
    /// `revision` too: whichever caller sees a change first records it, so the bump must go with it; otherwise the
    /// `publishDevices` that follows the connection change would find nothing changed and the revision already
    /// published, `setDevices` would skip it, and other clients would keep the stale flags.
    func listing(connected: @Sendable () -> Set<String>) -> (devices: [Device], revision: Int) {
        let live = connected().intersection(devices.map(\.id))
        if live != lastConnected {
            lastConnected = live
            revision += 1
        }
        let overlaid = devices.map { device in
            var device = withPushStatus(device)
            device.connected = live.contains(device.id)
            return device
        }
        return (overlaid, revision)
    }

    func device(forKey raw: Data) -> Device? {
        let encoded = raw.base64EncodedString()
        return devices.first { $0.publicKey == encoded }
    }

    /// `kind`: what the device said hello as when it paired (#433), so its first listing already shows it.
    func add(name: String, key: Data, kind: ClientKind? = nil) throws -> Device {
        let encoded = key.base64EncodedString()
        guard key.count == 32 else { throw ProtocolError(code: .invalidRequest, message: "A device key is 32 bytes.") }
        guard !devices.contains(where: { $0.publicKey == encoded }) else {
            throw ProtocolError(code: .invalidRequest, message: "This device is already paired.")
        }
        var id: String
        repeat {
            id = "d-" + (0..<4).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        } while devices.contains(where: { $0.id == id })
        let device = Device(id: id, name: DeviceName.sanitized(name), publicKey: encoded, addedAt: Self.wholeSeconds(now()), kind: kind)
        devices.append(device)
        do { try save() } catch {
            devices.removeAll { $0.id == id }
            throw error
        }
        revision += 1
        return device
    }

    func remove(id: String) throws -> Device? {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = devices.remove(at: index)
        let registration = registrations.removeValue(forKey: id)
        let delivery = deliveries.removeValue(forKey: id)
        do { try save() } catch {
            devices.insert(removed, at: index)
            registrations[id] = registration
            deliveries[id] = delivery
            throw error
        }
        lastSaved[id] = nil
        // Not paired any more, so not "connected" either: a listing while its connection winds down changes nothing.
        lastConnected.remove(id)
        revision += 1
        return removed
    }

    /// Records `lastSeen` in memory; written to disk at most once a minute per device (best effort: a failed save is
    /// logged and leaves the new `lastSeen` in memory, there is no rollback).
    func touch(id: String, at date: Date) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].lastSeen = Self.wholeSeconds(date)
        revision += 1
        if let last = lastSaved[id], date.timeIntervalSince(last) < Self.touchInterval { return }
        do {
            try save()
            lastSaved[id] = date
        } catch {
            Self.logger.error("Paired devices not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// Records the client kind the device said hello as (#433). True when it changed (saved, revision bumped); a failed
    /// save is logged and keeps the new kind in memory, like `touch`.
    func setKind(_ kind: ClientKind, id: String) -> Bool {
        guard let index = devices.firstIndex(where: { $0.id == id }), devices[index].kind != kind else { return false }
        devices[index].kind = kind
        revision += 1
        do { try save() } catch {
            Self.logger.error("Paired devices not saved: \(String(describing: error), privacy: .public)")
        }
        return true
    }

    /// The device's push registration (#1125): only the push sender reads it; it never goes on the wire.
    func pushRegistration(id: String) -> PushRegistration? { registrations[id] }

    /// Every device's push registration, by device id (the push sender's per-notification read).
    func pushRegistrations() -> [String: PushRegistration] { registrations }

    /// Drops device `id`'s registration only while it still names relay device `relayID` (the relay said that id is
    /// gone; a phone that registered again since keeps its new one). True when dropped.
    /// The last delivery stays (the listing then shows the device unregistered, with what the relay said).
    func forgetPush(id: String, relayID: String) throws -> Bool {
        guard registrations[id]?.id == relayID else { return false }
        return try dropRegistration(id: id, keepingDelivery: true)
    }

    /// Records what the relay made of the last push to device `id` (#1131), sent to relay device `relayID`. True when
    /// recorded (revision bumped): only while the registration still names `relayID` (a push to a registration the
    /// phone has since replaced says nothing about the new one). Best effort, like `touch`: a failed save is logged and
    /// keeps the delivery in memory.
    func recordPushDelivery(_ delivery: PushDelivery, id: String, relayID: String) -> Bool {
        guard registrations[id]?.id == relayID else { return false }
        deliveries[id] = delivery
        revision += 1
        do { try save() } catch {
            Self.logger.error("Paired devices not saved: \(String(describing: error), privacy: .public)")
        }
        return true
    }

    /// Stores `registration` as device `id`'s, replacing any earlier one (`push.register` comes on every connect). True
    /// when what listings show (`Device.push`) changed (revision bumped). Throws `notFound` for an unknown device and
    /// the save's error (nothing changed).
    func registerPush(_ registration: PushRegistration, id: String) throws -> Bool {
        guard devices.contains(where: { $0.id == id }) else { throw ProtocolError(code: .notFound, message: "This device isn't paired.") }
        var registration = registration
        registration.registeredAt = Self.wholeSeconds(now())
        let previous = registrations[id]
        registrations[id] = registration
        do { try save() } catch {
            registrations[id] = previous
            throw error
        }
        guard previous?.status != registration.status else { return false }
        revision += 1
        return true
    }

    /// Drops device `id`'s push registration and its last delivery (one kept after the relay said gone too). True when
    /// it had either (saved, revision bumped).
    func unregisterPush(id: String) throws -> Bool {
        try dropRegistration(id: id, keepingDelivery: false)
    }

    private func dropRegistration(id: String, keepingDelivery: Bool) throws -> Bool {
        let previous = registrations.removeValue(forKey: id)
        let delivery = keepingDelivery ? nil : deliveries.removeValue(forKey: id)
        guard previous != nil || delivery != nil else { return false }
        do { try save() } catch {
            registrations[id] = previous
            if let delivery { deliveries[id] = delivery }
            throw error
        }
        revision += 1
        return true
    }

    /// `Device.push`: the registration's status with the last delivery; a delivery without a registration (the relay
    /// said gone) shows unregistered.
    private func withPushStatus(_ device: Device) -> Device {
        var device = device
        let delivery = deliveries[device.id]
        guard var push = registrations[device.id]?.status ?? delivery.map({ _ in DevicePush(registered: false, kinds: [], muted: false) }) else {
            device.push = nil
            return device
        }
        push.lastSentAt = delivery?.sentAt
        push.lastResult = delivery?.result
        push.lastError = delivery?.error
        device.push = push
        return device
    }

    /// Dates are stored to the second, so what is in memory is what a reload returns.
    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private func save() throws {
        guard let database else { throw ProtocolError.databaseUnavailable }
        let encoder = PercolatorJSON.encoder()
        let rows = try devices.map {
            EntityRow(id: $0.id, json: try encoder.encode(StoredDevice(device: $0, push: registrations[$0.id], delivery: deliveries[$0.id])))
        }
        try database.writeEntities { try $0.replace(.device, with: rows) }
    }
}

/// How a phone asked this host to push to it (`push.register`, #1125, ADR 0033). Daemon only: `key` never goes on the
/// wire, in `device.list` or in any event.
struct PushRegistration: Codable, Sendable, Equatable {
    /// Canonical https origin (`PushRelay.origin`), in `push.relays` when it was registered.
    var relay: String
    /// The phone's device id at the relay.
    var id: String
    /// The 32-byte AES-256-GCM key for this (phone, host) pair.
    var key: Data
    var kinds: [NotificationKind]
    var muted: Bool
    var registeredAt: Date

    /// What listings show.
    var status: DevicePush { DevicePush(registered: true, kinds: kinds, muted: muted) }

    init(relay: String, id: String, key: Data, kinds: [NotificationKind], muted: Bool, registeredAt: Date) {
        self.relay = relay
        self.id = id
        self.key = key
        self.kinds = kinds
        self.muted = muted
        self.registeredAt = registeredAt
    }

    private enum CodingKeys: String, CodingKey { case relay, id, key, kinds, muted, registeredAt }

    /// A kind this build doesn't know is dropped; a key that isn't 32 bytes fails the registration (the row's device stays).
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        relay = try container.decode(String.self, forKey: .relay)
        id = try container.decode(String.self, forKey: .id)
        key = try container.decode(Data.self, forKey: .key)
        guard key.count == PushRelay.keyLength else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "A push key is 32 bytes")
        }
        kinds = try container.decode([String].self, forKey: .kinds).compactMap(NotificationKind.init(rawValue:))
        muted = try container.decode(Bool.self, forKey: .muted)
        registeredAt = try container.decode(Date.self, forKey: .registeredAt)
    }
}

/// What the relay made of the last push to a device (#1131): when, the result, a short error (`relayError` only).
struct PushDelivery: Codable, Sendable, Equatable {
    var sentAt: Date
    var result: PushDeliveryResult
    var error: String?
}

/// A paired device's database row: the `Device` fields plus its push registration under `pushRegistration` (nullable,
/// absent in rows written before #1125) and its last delivery under `pushDelivery` (#1131). Either that doesn't read is
/// dropped; the device stays.
private struct StoredDevice: Codable {
    var device: Device
    var push: PushRegistration?
    var delivery: PushDelivery?

    private enum CodingKeys: String, CodingKey { case pushRegistration, pushDelivery }

    init(device: Device, push: PushRegistration?, delivery: PushDelivery?) {
        self.device = device
        self.push = push
        self.delivery = delivery
    }

    init(from decoder: any Decoder) throws {
        device = try Device(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        push = (try? container.decodeIfPresent(PushRegistration.self, forKey: .pushRegistration)) ?? nil
        delivery = (try? container.decodeIfPresent(PushDelivery.self, forKey: .pushDelivery)) ?? nil
    }

    func encode(to encoder: any Encoder) throws {
        var device = device
        device.connected = nil
        device.isCurrent = nil
        device.push = nil
        try device.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(push, forKey: .pushRegistration)
        try container.encodeIfPresent(delivery, forKey: .pushDelivery)
    }
}
