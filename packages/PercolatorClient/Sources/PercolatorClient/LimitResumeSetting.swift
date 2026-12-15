import Foundation
import PercolatorProtocol

/// The auto-resume row (#912, #1399): `agent.autoResumeOnLimit` (send "continue" once a usage limit with a known reset
/// time has reset), at project level (`init(project:)`, with scope) and host level (`init(host:)`). Off when nothing
/// sets it, as the daemon applies it.
public struct LimitResumeSetting: Equatable, Sendable {
    /// Whether the agents resume on their own after a limit resets.
    public let isOn: Bool
    let settings: ProjectSettings?

    public init(project: Project?) {
        settings = project?.settings
        isOn = project?.settings?[.autoResumeOnLimit].effective?.boolValue ?? false
    }

    public init(host: HostSettings?) {
        settings = nil
        isOn = host?.autoResumeOnLimit ?? false
    }

    /// Whether a session of `project` resumes after a limit (the limit banner says so): the project's effective value
    /// (its layers over the host's), else the host's for a project without settings (not a git project, unknown).
    public static func applies(project: Project?, host: HostSettings?) -> Bool {
        project?.settings?[.autoResumeOnLimit].effective?.boolValue ?? host?.autoResumeOnLimit ?? false
    }

    /// The toggle's project edit (User scope); nil when it is already what applies.
    public func write(_ value: Bool) -> SettingWrite? {
        SettingWrite.edit(.bool(value), key: .autoResumeOnLimit, in: settings)
    }
}
