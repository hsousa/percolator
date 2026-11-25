import Foundation
import PercolatorProtocol
import SystemConfiguration

/// What this host calls itself (#974): the global config's `host.name`, else the Mac's computer name. Display only:
/// the `HostID` stays `HostIdentity`'s.
enum HostName {
    static func resolve(configured: String?, computerName: String?) -> String {
        if let name = cleaned(configured) ?? cleaned(computerName) { return name }
        // No computer name (never on a set-up Mac): the network name, without Bonjour's suffix.
        let network = ProcessInfo.processInfo.hostName
        return cleaned(network.hasSuffix(".local") ? String(network.dropLast(".local".count)) : network) ?? "Mac"
    }

    /// `DeviceName.cleaned` and trimmed; nil when nothing is left.
    static func cleaned(_ name: String?) -> String? {
        let name = DeviceName.cleaned(name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// System Settings › General › About's name.
    static func systemComputerName() -> String? {
        SCDynamicStoreCopyComputerName(nil, nil) as String?
    }
}
