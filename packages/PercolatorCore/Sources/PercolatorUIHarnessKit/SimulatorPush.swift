import Foundation

/// `POST /simulators/<udid>/push` body (#1214): a real notification for an app on an iOS capture run's own simulator,
/// which the runner can't post (`simctl push` runs on the Mac). A plain `aps` alert with no `mutable-content`, so the
/// app's service extension (it opens sealed relay pushes) stays out and iOS shows these words with the category's
/// actions (the ids the app registers).
public struct SimulatorPush: Codable, Equatable, Sendable {
    public var bundleID: String
    public var title: String
    public var body: String
    /// The app's notification category (`approval`, `question`): its actions show when the notification is expanded.
    public var category: String?
    public var threadID: String?

    public init(bundleID: String, title: String, body: String, category: String? = nil, threadID: String? = nil) {
        self.bundleID = bundleID
        self.title = title
        self.body = body
        self.category = category
        self.threadID = threadID
    }

    /// APNs' payload limit, which `simctl push` enforces too.
    static let maxPayload = 4096

    var problem: String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        guard !bundleID.isEmpty, bundleID.unicodeScalars.allSatisfy(allowed.contains) else { return "not a bundle id: \(bundleID)" }
        guard !title.isEmpty || !body.isEmpty else { return "a push needs a title or a body" }
        guard let size = try? payload().count, size <= Self.maxPayload else { return "the payload is over \(Self.maxPayload) bytes" }
        return nil
    }

    func payload() throws -> Data {
        var aps: [String: Any] = ["alert": ["title": title, "body": body]]
        if let category { aps["category"] = category }
        if let threadID { aps["thread-id"] = threadID }
        return try JSONSerialization.data(withJSONObject: ["aps": aps], options: [.sortedKeys])
    }

    /// The `xcrun` arguments that post it, its payload written to `payloadPath`.
    func simctlCommand(udid: String, payloadPath: String) -> [String] {
        ["simctl", "push", udid, bundleID, payloadPath]
    }
}
