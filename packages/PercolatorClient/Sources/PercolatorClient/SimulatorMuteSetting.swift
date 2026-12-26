import Foundation
import PercolatorProtocol

/// The row of `simulators.muteDuringTests` (#1612: a test run's simulators are silent on the Mac they run on), at host
/// level (`init(host:)`) and project level (`init(project:)`, with scope).
public struct SimulatorMuteSetting: Equatable, Sendable {
    public static var title: String { String(localized: "Mute simulators during test runs") }
    public static var hostDetail: String {
        String(localized: """
        Sessions’ own simulators, and the copies made for parallel testing, play no sound on this host while a test run uses them. \
        A simulator’s speaker button turns the sound on for that run.
        """)
    }
    public static var projectDetail: String {
        String(localized: "This project’s simulators play no sound while a test run uses them. A simulator’s speaker button turns the sound on for that run.")
    }

    /// nil: the host doesn't know the setting (an older daemon, not loaded yet), so its row is hidden.
    public let isOn: Bool?
    let settings: ProjectSettings?

    public init(host: HostSettings?) {
        settings = nil
        isOn = host?.simulatorsMuteDuringTests
    }

    public init(project: Project?) {
        settings = project?.settings
        isOn = project?.settings?[.muteSimulatorsDuringTests].effective?.boolValue
    }

    /// The toggle's project edit (User scope); nil when it is already what applies.
    public func write(_ value: Bool) -> SettingWrite? {
        SettingWrite.edit(.bool(value), key: .muteSimulatorsDuringTests, in: settings)
    }
}
