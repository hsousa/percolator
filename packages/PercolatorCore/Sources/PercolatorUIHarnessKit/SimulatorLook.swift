import Foundation

/// `POST /simulators/<udid>/look` body (#1185): how an iOS capture run's own simulator should look. The UI-test runner
/// can't run `simctl` (it lives in the simulator); it names its device by `SIMULATOR_UDID` and the harness sets the
/// status bar to 9:41 (full bars, charged) and the system appearance; `clearsStatusBar` undoes the status bar.
public struct SimulatorLook: Codable, Equatable, Sendable {
    /// `light` or `dark`.
    public var appearance: String
    /// The real status bar back instead of 9:41 (a capture run's teardown).
    public var clearsStatusBar: Bool

    public init(appearance: String, clearsStatusBar: Bool = false) {
        self.appearance = appearance
        self.clearsStatusBar = clearsStatusBar
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try container.decode(String.self, forKey: .appearance)
        clearsStatusBar = try container.decodeIfPresent(Bool.self, forKey: .clearsStatusBar) ?? false
    }

    var problem: String? {
        ["light", "dark"].contains(appearance) ? nil : "appearance must be light or dark, not \(appearance)"
    }

    /// A canonical device UUID: never `booted` or a name (another checkout's simulator).
    static func isUDID(_ text: String) -> Bool {
        UUID(uuidString: text)?.uuidString == text.uppercased() && text.count == 36
    }

    /// The `xcrun` arguments that apply it, in order.
    func simctlCommands(udid: String) -> [[String]] {
        let statusBar = clearsStatusBar
            ? ["simctl", "status_bar", udid, "clear"]
            : ["simctl", "status_bar", udid, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
               "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100"]
        return [statusBar, ["simctl", "ui", udid, "appearance", appearance]]
    }
}
