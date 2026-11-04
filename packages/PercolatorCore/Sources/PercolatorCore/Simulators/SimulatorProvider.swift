import Foundation
import PercolatorProtocol

/// iOS Simulator `DeviceProvider` (the only one for now; Android would be another). Lists, boots and shuts down.
actor SimulatorProvider {
    private let simctl: any SimctlRunning
    init(simctl: any SimctlRunning) { self.simctl = simctl }

    func devices() async throws -> [SimulatorDevice] {
        let data = try await map { try await simctl.run(["list", "devices", "-j"]) }
        struct Listing: Decodable {
            struct Entry: Decodable { let udid: String; let name: String; let state: String; let isAvailable: Bool? }
            let devices: [String: [Entry]]
        }
        let listing = try JSONDecoder().decode(Listing.self, from: data)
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
            // Booted first (what a user most likely wants), then by name.
            (lhs.state == .booted) != (rhs.state == .booted) ? lhs.state == .booted : lhs.name < rhs.name
        } }
    }

    func boot(udid: String) async throws {
        try Self.validate(udid)
        do { _ = try await map { try await simctl.run(["boot", udid]) } } catch let error as ProtocolError {
            if error.message.contains("current state: Booted") { return }
            throw error
        }
    }

    func shutdown(udid: String) async throws {
        try Self.validate(udid)
        do { _ = try await map { try await simctl.run(["shutdown", udid]) } } catch let error as ProtocolError {
            if error.message.contains("current state: Shutdown") { return }
            throw error
        }
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-0` → `iOS 27.0`.
    static func runtimeName(_ id: String) -> String? {
        guard let tail = id.split(separator: ".").last else { return nil }
        let parts = tail.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return nil }
        return "\(platform) " + parts.dropFirst().joined(separator: ".")
    }

    /// A udid reaches `simctl` as an argument, so it must never look like a flag or carry anything but id characters:
    /// a canonical UUID, or (unit-test fixtures like `A1`) 1–36 hex digits and `-` not starting with `-`.
    static func validate(_ udid: String) throws {
        let isUUID = UUID(uuidString: udid) != nil
        let isShortHexID = (1...36).contains(udid.count)
            && !udid.hasPrefix("-")
            && udid.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") }
        guard isUUID || isShortHexID else {
            throw ProtocolError(code: .invalidRequest, message: "Not a simulator id")
        }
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
