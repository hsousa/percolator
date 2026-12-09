import Foundation
import PercolatorProtocol

/// Pins that keep booted simulators up (ADR 0044, #1306): per uppercased udid and pinner (nil = the person), until when.
/// A device's pin is the one ending last. In memory only: a restarted daemon has none. A pinner's pin extends, never
/// shortens; an expired one is dropped on the next read. A session's pins go with its archive or project removal (#1330).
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
    private var pins: [String: [SessionID?: Pin]] = [:]
    /// Per session, when its tool connections last held or attached each uppercased udid.
    private var toolUses: [SessionID: [String: Date]] = [:]

    init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// Pins each of `udids` for `minutes` (clamped to `SimulatorKeep.minutes`) from now, as `by`'s pin: it becomes the
    /// later of the one `by` had and this one. Each device's pin now (anyone's), by uppercased udid.
    @discardableResult
    func pin(_ udids: Set<String>, minutes: Int, by session: SessionID?) -> [String: Date] {
        let placed = now()
        let until = placed.addingTimeInterval(TimeInterval(SimulatorKeep.clamped(minutes) * 60))
        var result: [String: Date] = [:]
        for udid in udids.map({ $0.uppercased() }) {
            if (pins[udid]?[session]?.keptUntil ?? .distantPast) < until {
                pins[udid, default: [:]][session] = Pin(keptUntil: until, bySessionID: session, keptAt: placed)
            }
            result[udid] = active(udid)?.keptUntil
        }
        return result
    }

    /// Every pin in force, by uppercased udid.
    func active() -> [String: Pin] {
        var result: [String: Pin] = [:]
        for udid in Array(pins.keys) { result[udid] = active(udid) }
        return result
    }

    /// `udid`'s pin in force, if any: the one ending last (of two ending together, the one placed first).
    func active(_ udid: String) -> Pin? {
        let key = udid.uppercased()
        let date = now()
        let live = pins[key]?.filter { $0.value.keptUntil > date } ?? [:]
        pins[key] = live.isEmpty ? nil : live
        return live.values.max {
            ($0.keptUntil, $1.keptAt ?? .distantPast) < ($1.keptUntil, $0.keptAt ?? .distantPast)
        }
    }

    /// Whether anyone but `sessions` (the person counts) keeps `udid` up now.
    func isPinned(_ udid: String, ignoring sessions: Set<SessionID>) -> Bool {
        let date = now()
        return pins[udid.uppercased()]?.contains { pinner, pin in
            pin.keptUntil > date && pinner.map { !sessions.contains($0) } != false
        } == true
    }

    /// Drops `session`'s own pins and recorded tool uses; the person's and other sessions' stay.
    func release(session: SessionID) {
        for udid in Array(pins.keys) {
            pins[udid]?[session] = nil
            if pins[udid]?.isEmpty == true { pins[udid] = nil }
        }
        toolUses[session] = nil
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
    /// False for an unknown or archived session: a pin it placed while being archived is taken back.
    var isLive: @Sendable (SessionID) async -> Bool = { _ in true }

    /// nil when the session is no longer live: nothing stays pinned.
    private func place(_ devices: Set<String>, minutes: Int, by session: SessionID) async -> [String: Date]? {
        let kept = await pins.pin(devices, minutes: minutes, by: session)
        // Asked after the pin: an archive committed before it either released it or is seen here.
        guard await isLive(session) else {
            await pins.release(session: session)
            return nil
        }
        return kept
    }

    /// 30 minutes on the session's booted owned devices and the booted ones its tools used in the last 30 min. None
    /// booted, the device list can't be read, or the session is unknown or archived -> nothing.
    func pinAutomatically(session: SessionID) async {
        guard let candidates = await sessionUDIDs(session) else { return }
        guard !candidates.isEmpty, let booted = try? await bootedUDIDs() else { return }
        let devices = candidates.intersection(booted)
        guard !devices.isEmpty else { return }
        _ = await place(devices, minutes: SimulatorKeep.defaultMinutes, by: session)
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
        let placed = await place(devices, minutes: SimulatorKeep.clamped(params.minutes), by: params.sessionID)
        await changed()
        guard let kept = placed else { throw ProtocolError(code: .notFound, message: "The session is archived") }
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
