import Foundation

/// What routing reads from an `.xctestrun` plist: v2 `TestConfigurations[].TestTargets[]`, v1 targets at the top level.
public enum XCTestRun {
    public struct Target: Equatable, Sendable {
        public var name: String
        public var isUI: Bool
        public var isMac: Bool

        public init(name: String, isUI: Bool, isMac: Bool = true) {
            self.name = name
            self.isUI = isUI
            self.isMac = isMac
        }
    }

    /// How a products folder (`Debug-iphonesimulator`) of another platform ends.
    private static let otherPlatforms = ["iphone", "appletv", "watch", "xr"].flatMap { ["-\($0)os", "-\($0)simulator"] }

    /// The scheme the file says it was built for.
    public static func scheme(_ data: Data) -> String? {
        let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        let container = (plist?["__xctestrun_metadata__"] as? [String: Any])?["ContainerInfo"] ?? plist?["ContainerInfo"]
        return (container as? [String: Any])?["SchemeName"] as? String
    }

    /// Sorted by name, one per name; nil = not an `.xctestrun` we can read.
    public static func targets(_ data: Data) -> [Target]? {
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return nil
        }
        let entries: [[String: Any]] = if let configurations = plist["TestConfigurations"] as? [[String: Any]] {
            configurations.flatMap { $0["TestTargets"] as? [[String: Any]] ?? [] }
        } else {
            plist.filter { $0.key != "__xctestrun_metadata__" }.compactMap { $0.value as? [String: Any] }
        }
        var targets: [String: Target] = [:]
        for entry in entries {
            guard let name = entry["BlueprintName"] as? String else { continue }
            let paths = [entry["TestHostPath"], entry["TestBundlePath"]].compactMap { $0 as? String }
            let isMac = !paths.flatMap { $0.split(separator: "/") }.contains { folder in
                otherPlatforms.contains { folder.hasSuffix($0) }
            }
            targets[name] = Target(name: name, isUI: entry["IsUITestBundle"] as? Bool == true, isMac: isMac)
        }
        return targets.isEmpty ? nil : targets.values.sorted { $0.name < $1.name }
    }
}
