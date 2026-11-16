import Foundation
import OSLog
import PercolatorProtocol

/// The devices paired with this Mac (`<home>/remote/devices.json`, 0600).
actor DeviceStore {
    /// Its executor (#761): pairing, removal and touches rewrite the file synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.devices"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private static let schemaVersion = 1
    private static let touchInterval: TimeInterval = 60
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "devices")

    private struct File: Codable {
        var version: Int
        var devices: [Device]

        init(version: Int, devices: [Device]) {
            self.version = version
            self.devices = devices
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            devices = try container.decodeIfPresent([Device].self, forKey: .devices) ?? []
        }
    }

    private let file: URL
    private let now: @Sendable () -> Date
    private var devices: [Device] = []
    private var lastSaved: [String: Date] = [:]
    /// Bumped by every change to `devices`, and by a change in which of them are connected (`listing(connected:)`).
    private(set) var revision = 0
    /// The connected device ids `listing(connected:)` saw last.
    private var lastConnected: Set<String> = []

    init(file: URL, now: @Sendable @escaping () -> Date = Date.init) {
        self.file = file
        self.now = now
    }

    /// Missing file is empty; an unreadable one, or one written by a newer version, also loads empty (logged) and is left
    /// untouched until a later change is saved.
    func load() {
        devices = []
        lastSaved = [:]
        lastConnected = []
        revision += 1
        guard let data = try? Data(contentsOf: file) else { return }
        do {
            let decoded = try PercolatorJSON.decoder().decode(File.self, from: data)
            guard decoded.version <= Self.schemaVersion else {
                Self.logger.error("devices.json is version \(decoded.version), newer than \(Self.schemaVersion); ignoring it")
                return
            }
            var seenIDs = Set<String>()
            var seenKeys = Set<String>()
            // First wins: a later entry with a repeated id or public key is dropped.
            devices = decoded.devices.filter {
                PercolatorPaths.isSafeFileName($0.id) && !seenIDs.contains($0.id) && !seenKeys.contains($0.publicKey)
                    && seenIDs.insert($0.id).inserted && seenKeys.insert($0.publicKey).inserted
            }.map { device in
                // Live state, never stored: a file that carries it (written by hand) doesn't bring it back.
                var device = device
                device.connected = nil
                return device
            }
        } catch {
            Self.logger.error("devices.json is unreadable: \(String(describing: error), privacy: .public)")
        }
    }

    func all() -> [Device] { devices }

    /// The list with the revision it was read at, read in one actor turn (for `StateStore.setDevices`).
    func listing() -> (devices: [Device], revision: Int) { (devices, revision) }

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
            var device = device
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
        do { try save() } catch {
            devices.insert(removed, at: index)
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
            Self.logger.error("devices.json not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// Records the client kind the device said hello as (#433). True when it changed (saved, revision bumped); a failed
    /// save is logged and keeps the new kind in memory, like `touch`.
    func setKind(_ kind: ClientKind, id: String) -> Bool {
        guard let index = devices.firstIndex(where: { $0.id == id }), devices[index].kind != kind else { return false }
        devices[index].kind = kind
        revision += 1
        do { try save() } catch {
            Self.logger.error("devices.json not saved: \(String(describing: error), privacy: .public)")
        }
        return true
    }

    /// Dates are stored to the second, so what is in memory is what a reload returns.
    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private func save() throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try PercolatorJSON.encoder().encode(File(version: Self.schemaVersion, devices: devices))
        try PrivateFile.write(data, to: file)
    }
}
