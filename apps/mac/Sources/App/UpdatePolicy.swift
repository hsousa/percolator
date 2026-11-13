import Foundation

/// Whether Sparkle may run: only with an `https` feed (`SUFeedURL`) and a public key (`SUPublicEDKey`) in the
/// Info.plist, and never under UI tests or while hosting unit tests. Debug has no feed, and a Release build made before
/// the key exists has no key (`Config/Percolator.xcconfig`), so neither starts the updater.
enum UpdatePolicy {
    static func allowsUpdates(info: [String: Any]?, options: LaunchOptions) -> Bool {
        guard !options.isUITesting, !options.isUnitTesting, let info else { return false }
        guard let feed = info["SUFeedURL"] as? String,
              let url = URL(string: feed),
              url.scheme?.lowercased() == "https",
              url.host()?.isEmpty == false
        else { return false }
        guard let key = info["SUPublicEDKey"] as? String else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
