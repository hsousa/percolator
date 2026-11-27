import Foundation

/// The UI test targets an Xcode project declares, read from its files before any build (no tool runs): `project.pbxproj`
/// or the JSON `project.xcproj`.
public enum XcodeProjectScan {
    public struct UITarget: Equatable, Sendable {
        public var name: String
        /// Its settings say it builds for macOS; false also when we cannot tell.
        public var isMac: Bool

        public init(name: String, isMac: Bool) {
            self.name = name
            self.isMac = isMac
        }
    }

    private static let includeDepth = 8

    /// `config` reads an xcconfig by its path relative to the project's folder. nil = not a project we can read.
    public static func uiTargets(_ data: Data, config: (String) -> String?) -> [UITarget]? {
        // JSON first: a JSON project is never a valid property list, and the reverse.
        if let json = (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) as? [String: Any] {
            return jsonTargets(json, config: config)
        }
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let objects = plist["objects"] as? [String: [String: Any]] else { return nil }
        return pbxprojTargets(objects, root: plist["rootObject"] as? String)
    }

    private static func pbxprojTargets(_ objects: [String: [String: Any]], root: String?) -> [UITarget] {
        func sdk(of owner: [String: Any]?) -> String? {
            guard let list = (owner?["buildConfigurationList"] as? String).flatMap({ objects[$0] }),
                  let configurations = list["buildConfigurations"] as? [String] else { return nil }
            return configurations.lazy.compactMap { (objects[$0]?["buildSettings"] as? [String: Any])?["SDKROOT"] as? String }.first
        }
        let projectSDK = sdk(of: root.flatMap { objects[$0] })
        return objects.values.compactMap { target -> UITarget? in
            guard target["isa"] as? String == "PBXNativeTarget",
                  target["productType"] as? String == "com.apple.product-type.bundle.ui-testing",
                  let name = target["name"] as? String else { return nil }
            return UITarget(name: name, isMac: isMac(sdk(of: target) ?? projectSDK))
        }.sorted { $0.name < $1.name }
    }

    private static func jsonTargets(_ json: [String: Any], config: (String) -> String?) -> [UITarget]? {
        guard let targets = json["targets"] as? [[String: Any]] else { return nil }
        func sdk(of owner: [String: Any], key: String) -> String? {
            for entry in owner[key] as? [[String: Any]] ?? [] {
                if let inline = (entry["build-settings"] as? [String: Any])?["SDKROOT"] as? String { return inline }
                if let file = entry["file"] as? String, let sdk = xcconfigSDK(file, config: config, depth: 0) { return sdk }
            }
            return nil
        }
        let projectSDK = sdk(of: json, key: "configurations")
        return targets.compactMap { target -> UITarget? in
            guard target["product-type"] as? String == "bundle.ui-testing", let name = target["name"] as? String else { return nil }
            return UITarget(name: name, isMac: isMac(sdk(of: target, key: "specialized-configurations") ?? projectSDK))
        }.sorted { $0.name < $1.name }
    }

    /// The last unconditional `SDKROOT` of the file and what it includes, as Xcode applies them.
    private static func xcconfigSDK(_ path: String, config: (String) -> String?, depth: Int) -> String? {
        guard depth < includeDepth, let text = config(path) else { return nil }
        var sdk: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let code = (line.range(of: "//").map { line[..<$0.lowerBound] } ?? line).trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("#include") {
                let parts = code.split(separator: "\"")
                guard parts.count > 1 else { continue }
                let folder = (path as NSString).deletingLastPathComponent
                let included = (folder as NSString).appendingPathComponent(String(parts[1]))
                sdk = xcconfigSDK(included, config: config, depth: depth + 1) ?? sdk
            } else if let equals = code.firstIndex(of: "="), code[..<equals].trimmingCharacters(in: .whitespaces) == "SDKROOT" {
                sdk = code[code.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return sdk
    }

    private static func isMac(_ sdk: String?) -> Bool { sdk?.hasPrefix("macosx") == true }

    /// The projects a `contents.xcworkspacedata` references, relative to the workspace's folder (or absolute); nil =
    /// unreadable.
    public static func workspaceProjects(_ data: Data) -> [String]? {
        let reader = WorkspaceReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        return parser.parse() && reader.isWorkspace ? reader.projects : nil
    }

    private final class WorkspaceReader: NSObject, XMLParserDelegate {
        var isWorkspace = false
        var projects: [String] = []
        /// The folder of each open `Group`.
        private var groups: [String] = []

        func parser(
            _ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String]
        ) {
            if element == "Workspace" { isWorkspace = true }
            guard element == "Group" || element == "FileRef" else { return }
            let path = resolve(attributes["location"] ?? "group:")
            if element == "Group" {
                groups.append(path)
            } else if path.hasSuffix(".xcodeproj") {
                projects.append(path)
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element == "Group" { _ = groups.popLast() }
        }

        private func resolve(_ location: String) -> String {
            let parts = location.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return location }
            let path = String(parts[1]), parent = groups.last ?? ""
            guard parts[0] == "group", !parent.isEmpty else { return path }
            return path.isEmpty ? parent : (parent as NSString).appendingPathComponent(path)
        }
    }
}
