import Foundation
import PercolatorProtocol

/// The name this device pairs under (#433), chosen on the pairing sheet and offered again next time. Kept in the
/// flavor's App Group defaults (nil defaults: memory only, for `-UITesting` launches).
@MainActor
final class DeviceNameDefaults {
    static let key = "PercolatorDeviceName"
    private let defaults: UserDefaults?
    private var memory: String?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    /// The saved name, else `fallback` (the device model: no device-name entitlement).
    func name(fallback: String) -> String {
        let saved = defaults.map { $0.string(forKey: Self.key) } ?? memory
        guard let saved, !DeviceName.cleaned(saved).isEmpty else { return fallback }
        return saved
    }

    func save(_ name: String) {
        if let defaults { defaults.set(name, forKey: Self.key) } else { memory = name }
    }
}
