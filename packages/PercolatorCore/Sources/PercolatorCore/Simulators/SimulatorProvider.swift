import Foundation
import PercolatorProtocol

typealias SimulatorIDValidator = @Sendable (String) throws -> Void

/// iOS Simulator `DeviceProvider` (the only one for now; Android would be another). Lists, boots and shuts down.
actor SimulatorProvider {
    private let simctl: any SimctlRunning
    private let validator: SimulatorIDValidator
    init(simctl: any SimctlRunning, validator: @escaping SimulatorIDValidator = SimulatorProvider.validateUUID) {
        self.simctl = simctl
        self.validator = validator
    }

    /// udid -> `deviceTypeIdentifier` from the last successful `devices()` (Core only, not on the wire: frames #351).
    private var deviceTypes: [String: String] = [:]

    /// `udid`'s device type id as the last list showed it; nil when unlisted or never listed (no `simctl` run here).
    func deviceType(of udid: String) -> String? { deviceTypes[udid] }

    func devices() async throws -> [SimulatorDevice] {
        let data = try await map { try await simctl.run(["list", "devices", "-j"]) }
        struct Listing: Decodable {
            struct Entry: Decodable {
                let udid: String; let name: String; let state: String; let isAvailable: Bool?; let deviceTypeIdentifier: String?
            }
            let devices: [String: [Entry]]
        }
        let listing = try JSONDecoder().decode(Listing.self, from: data)
        var types: [String: String] = [:]
        for entries in listing.devices.values {
            for entry in entries { if let type = entry.deviceTypeIdentifier { types[entry.udid] = type } }
        }
        deviceTypes = types
        return listing.devices.compactMap { runtimeID, entries -> (String, [SimulatorDevice])? in
            guard let runtime = Self.runtimeName(runtimeID), runtime.hasPrefix("iOS") else { return nil }
            let devices = entries.filter { $0.isAvailable ?? true }.map {
                SimulatorDevice(udid: $0.udid, name: $0.name, runtime: runtime,
                                state: SimulatorBootState(rawValue: $0.state) ?? .unknown, isAvailable: true)
            }
            return (runtime, devices)
        }
        .sorted { $0.0 > $1.0 }
        .flatMap { $0.1.sorted { lhs, rhs in
            // Booted first (what a user most likely wants), then by name, then udid (stable for same-name devices).
            if (lhs.state == .booted) != (rhs.state == .booted) { return lhs.state == .booted }
            return lhs.name == rhs.name ? lhs.udid < rhs.udid : lhs.name < rhs.name
        } }
    }

    func boot(udid: String) async throws {
        try validator(udid)
        do { _ = try await map { try await simctl.run(["boot", udid]) } } catch let error as ProtocolError {
            if error.message.contains("current state: Booted") { return }
            throw error
        }
    }

    func shutdown(udid: String) async throws {
        try validator(udid)
        do { _ = try await map { try await simctl.run(["shutdown", udid]) } } catch let error as ProtocolError {
            if error.message.contains("current state: Shutdown") { return }
            throw error
        }
    }

    /// `simctl erase <udid>` (the caller checks the device is shut down; simctl refuses a booted one anyway).
    func erase(udid: String) async throws {
        try validator(udid)
        _ = try await map { try await simctl.run(["erase", udid]) }
    }

    /// Runs `simctl <arguments>` (the caller validated them), errors mapped like boot/shutdown.
    func run(_ arguments: [String]) async throws {
        _ = try await map { try await simctl.run(arguments) }
    }

    /// `udid`'s boot state from `devices()`; nil when it isn't listed (unknown, unavailable or not iOS).
    func state(of udid: String) async throws -> SimulatorBootState? {
        try await devices().first { $0.udid == udid }?.state
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-0` → `iOS 27.0`.
    static func runtimeName(_ id: String) -> String? {
        guard let tail = id.split(separator: ".").last else { return nil }
        let parts = tail.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return nil }
        return "\(platform) " + parts.dropFirst().joined(separator: ".")
    }

    /// A udid reaches `simctl` as an argument, so it must never look like a flag or carry anything but id characters.
    /// Production check: a canonical UUID (what `simctl` hands out).
    static func validateUUID(_ udid: String) throws {
        guard UUID(uuidString: udid) != nil else { throw ProtocolError(code: .invalidRequest, message: "Not a simulator id") }
    }

    private func map<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as SimctlError {
            switch error {
            case .xcrunMissing: throw ProtocolError(code: .simulatorUnavailable, message: "Xcode command line tools aren't available")
            case .timedOut: throw ProtocolError(code: .simulatorUnavailable, message: "simctl timed out")
            case .outputTooLarge: throw ProtocolError(code: .simulatorUnavailable, message: "simctl output was too large")
            case .failed(_, let message): throw ProtocolError(code: .simulatorUnavailable, message: message)
            }
        }
    }
}
