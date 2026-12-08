import Foundation

/// The app in front of a booted device, read from `simctl spawn <udid> launchctl list` (#1308). Pure.
enum SimulatorForegroundApp {
    /// Running apps are `UIKitApplication:<bundle>[…]` lines with a PID. iOS keeps Apple's own ones running behind
    /// (Spotlight, the widget renderer), and the list doesn't say which is in front: the one running app that isn't
    /// Apple's, else nil.
    static func bundleID(inLaunchctlList data: Data) -> String? {
        let prefix = "UIKitApplication:"
        var found: Set<String> = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 3, Int32(fields[0]) != nil, fields[2].hasPrefix(prefix) else { continue }
            let bundle = String(fields[2].dropFirst(prefix.count).prefix { $0 != "[" })
            if !bundle.isEmpty, !bundle.hasPrefix("com.apple.") { found.insert(bundle) }
        }
        return found.count == 1 ? found.first : nil
    }
}
