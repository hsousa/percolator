import Foundation
import PercolatorProtocol

/// Pins that keep booted simulators up (ADR 0044, #1306): per uppercased udid, until when and by whom (nil = the person).
/// In memory only: a restarted daemon has none. A pin extends, never shortens; an expired one is dropped on the next read.
/// Also remembers which devices each session's tool connections used, for the automatic pin.
actor SimulatorPins {
    struct Pin: Sendable, Equatable {
        var keptUntil: Date
        /// nil when the person pinned it.
        var bySessionID: SessionID?
        /// When the pin ending at `keptUntil` was placed.
        var keptAt: Date?
    }

    /// How far back a session's tool use of a device counts for its automatic pin.
    static let toolUseWindow: TimeInterval = 30 * 60

    private let now: @Sendable () -> Date
    private var pins: [String: Pin] = [:]
    /// Per session, when its tool connections last held or attached each uppercased udid.
    private var toolUses: [SessionID: [String: Date]] = [:]

    init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// Pins each of `udids` for `minutes` (clamped to `SimulatorKeep.minutes`) from now: `keptUntil` becomes the later of
    /// the pin it had and this one; `by` replaces the pinner only when this pin extends it. The pins now, by uppercased udid.
    @discardableResult
    func pin(_ udids: Set<String>, minutes: Int, by session: SessionID?) -> [String: Date] {
        let placed = now()
        let until = placed.addingTimeInterval(TimeInterval(SimulatorKeep.clamped(minutes) * 60))
        var result: [String: Date] = [:]
        for udid in udids.map({ $0.uppercased() }) {
            if let existing = active(udid), existing.keptUntil >= until {
                result[udid] = existing.keptUntil
                continue
            }
            pins[udid] = Pin(keptUntil: until, bySessionID: session, keptAt: placed)
            result[udid] = until
        }
        return result
    }

    /// Every pin in force, by uppercased udid.
    func active() -> [String: Pin] {
        let date = now()
        pins = pins.filter { $0.value.keptUntil > date }
        return pins
    }

    /// `udid`'s pin in force, if any.
    func active(_ udid: String) -> Pin? {
        let key = udid.uppercased()
        guard let pin = pins[key] else { return nil }
        guard pin.keptUntil > now() else {
            pins[key] = nil
            return nil
        }
        return pin
    }

    /// A tool connection of `session` held or attached `udid` now. Drops every session's uses past `toolUseWindow`.
    func noteToolUse(session: SessionID, udid: String) {
        let since = now().addingTimeInterval(-Self.toolUseWindow)
        toolUses = toolUses.compactMapValues { uses in
            let recent = uses.filter { $0.value >= since }
            return recent.isEmpty ? nil : recent
        }
        toolUses[session, default: [:]][udid.uppercased()] = now()
    }

    /// Sessions with a recorded tool use (tests).
    var toolUseSessions: Set<SessionID> { Set(toolUses.keys) }

    /// Drops the pins of devices no longer booted (uppercased udids): one shut down or erased and booted again later
    /// starts unpinned.
    func retain(booted: Set<String>) {
        pins = pins.filter { booted.contains($0.key) }
    }

    /// The uppercased udids `session`'s tool connections held or attached in the last `toolUseWindow`.
    func recentToolUDIDs(session: SessionID) -> Set<String> {
        let since = now().addingTimeInterval(-Self.toolUseWindow)
        let recent = (toolUses[session] ?? [:]).filter { $0.value >= since }
        toolUses[session] = recent.isEmpty ? nil : recent
        return Set(recent.keys)
    }
}

/// Resolves which devices a session's pin covers and places it (#1306): the automatic one when the session reports or is
/// notified about, and `simulator.keep`.
struct SimulatorKeeper: Sendable {
    let pins: SimulatorPins
    /// The udids the session's checkout owns (registry, any letter case); nil for an unknown or archived session.
    let ownedUDIDs: @Sendable (SessionID) async -> Set<String>?
    /// Every booted device, uppercased.
    let bootedUDIDs: @Sendable () async throws -> Set<String>
    /// A pin changed: the inventory looks again (shows `kept`).
    let changed: @Sendable () async -> Void

    /// 30 minutes on the session's booted owned devices and the booted ones its tools used in the last 30 min. None
    /// booted, the device list can't be read, or the session is unknown or archived -> nothing.
    func pinAutomatically(session: SessionID) async {
        guard let candidates = await sessionUDIDs(session) else { return }
        guard !candidates.isEmpty, let booted = try? await bootedUDIDs() else { return }
        let devices = candidates.intersection(booted)
        guard !devices.isEmpty else { return }
        await pins.pin(devices, minutes: SimulatorKeep.defaultMinutes, by: session)
        await changed()
    }

    /// `simulator.keep`: `udid` (validated, must be booted), else the session's booted devices as the automatic pin
    /// takes them (none -> `notFound`).
    func keep(_ params: SimulatorKeepParams, validator: SimulatorIDValidator) async throws -> SimulatorKept {
        let booted: Set<String>
        if let udid = params.udid { try validator(udid) }
        do { booted = try await bootedUDIDs() } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't list simulators: \(error)")
        }
        let devices: Set<String>
        if let udid = params.udid {
            guard booted.contains(udid.uppercased()) else {
                throw ProtocolError(code: .notFound, message: "Simulator \(udid) isn't booted")
            }
            devices = [udid.uppercased()]
        } else {
            devices = (await sessionUDIDs(params.sessionID) ?? []).intersection(booted)
            guard !devices.isEmpty else {
                throw ProtocolError(code: .notFound, message: "This session has no booted simulator to keep")
            }
        }
        let kept = await pins.pin(devices, minutes: SimulatorKeep.clamped(params.minutes), by: params.sessionID)
        await changed()
        return SimulatorKept(devices: kept.sorted { $0.key < $1.key }.map { SimulatorKept.Device(udid: $0.key, keptUntil: $0.value) })
    }

    /// What a session's pin covers, uppercased: its checkout's devices and the ones its tools used in the last 30 min;
    /// nil for an unknown or archived session.
    private func sessionUDIDs(_ session: SessionID) async -> Set<String>? {
        guard let owned = await ownedUDIDs(session) else { return nil }
        return Set(owned.map { $0.uppercased() }).union(await pins.recentToolUDIDs(session: session))
    }

    /// `slots.simulatorKeep`: the person pins a booted device (validated); not booted -> nothing.
    func personKeep(_ params: SlotSimulatorKeepParams, validator: SimulatorIDValidator) async throws {
        try validator(params.udid)
        let booted: Set<String>
        do { booted = try await bootedUDIDs() } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't list simulators: \(error)")
        }
        guard booted.contains(params.udid.uppercased()) else { return }
        await pins.pin([params.udid], minutes: SimulatorKeep.clamped(params.minutes), by: nil)
        await changed()
    }
}
