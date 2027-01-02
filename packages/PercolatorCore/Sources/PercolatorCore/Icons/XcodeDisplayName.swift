import Foundation
import PercolatorProtocol

/// The display name of an Xcode project's main application target that has one (`ordered`), as its Release build would show it:
/// `INFOPLIST_KEY_CFBundleDisplayName`, else `CFBundleDisplayName` in its Info.plist. Reads `project.xcproj` (JSON) or
/// `project.pbxproj`, and the xcconfig files they name. Anything unexpected is no name.
struct XcodeDisplayName {
    static let maxProjectBytes = 4 * 1_048_576
    static let maxFileBytes = 262_144
    static let maxTargets = 50
    private static let setting = "INFOPLIST_KEY_CFBundleDisplayName"
    private static let plistKey = "CFBundleDisplayName"

    /// The repository root, canonical: no file outside it is read.
    let root: URL

    /// One application target: its settings, strongest first.
    struct Target {
        var name: String
        var layers: [BuildSettings.Layer]
    }

    /// `project`: the repo-relative `*.xcodeproj`. A name that says development build is taken only when no target has another.
    func read(project: String, rules: ProjectPathRules) -> DetectedName? {
        let folder = (project as NSString).deletingLastPathComponent
        let projectName = ((project as NSString).lastPathComponent as NSString).deletingPathExtension
        let rules = rules.adding(projectName)
        var fallback: DetectedName?
        for target in Self.ordered(targets(project: project, folder: folder), rules: rules).prefix(Self.maxTargets) {
            guard let name = name(target, project: project, folder: folder, projectName: projectName) else { continue }
            guard rules.isDevelopment(name.value) else { return name }
            fallback = fallback ?? name
        }
        return fallback
    }

    /// Main targets first: no sample or test app at all; development builds and helpers last, those named like the project
    /// before others; else as the project lists them. `rules` knows the Xcode project's name too.
    static func ordered(_ targets: [Target], rules: ProjectPathRules) -> [Target] {
        targets.filter { !rules.isSample($0.name) }.enumerated().map { index, target in
            let name = target.name
            let isNamed = rules.isProject(name)
            return (target: target, rank: [rules.isDevelopment(name) ? 1 : 0, !isNamed && ProjectPathRules.isSecondary(name) ? 1 : 0, isNamed ? 0 : 1, index])
        }.sorted { $0.rank.lexicographicallyPrecedes($1.rank) }.map(\.target)
    }

    private func name(_ target: Target, project: String, folder: String, projectName: String) -> DetectedName? {
        let settings = BuildSettings(layers: target.layers + [
            .init(values: ["PRODUCT_NAME": "$(TARGET_NAME)", "TARGET_NAME": target.name, "PROJECT_NAME": projectName,
                           "SRCROOT": ".", "PROJECT_DIR": "."])
        ])
        if let found = settings.lookup(Self.setting), let name = settings.resolve(found.value).flatMap(ProjectIdentityDetector.cleaned) {
            return DetectedName(value: name, file: found.file ?? project, key: Self.setting)
        }
        if let file = settings.lookup("INFOPLIST_FILE").flatMap({ settings.resolve($0.value) }).flatMap({ contained($0, in: folder) }),
           let text = text(file), let raw = Self.plistString(Self.plistKey, in: text),
           let name = settings.resolve(raw).flatMap(ProjectIdentityDetector.cleaned) {
            return DetectedName(value: name, file: file, key: Self.plistKey)
        }
        return nil
    }

    private func targets(project: String, folder: String) -> [Target] {
        if let data = IconImageStore.readRegularFile(root.appending(path: "\(project)/project.xcproj"), max: Self.maxProjectBytes) {
            return jsonTargets(data, folder: folder)
        }
        guard let data = IconImageStore.readRegularFile(root.appending(path: "\(project)/project.pbxproj"), max: Self.maxProjectBytes),
              let plist = OpenStepPlist.parse(data) else { return [] }
        return PBXProject(plist).applicationTargets { file(folder: folder, path: $0) }
    }

    /// The xcconfig at `path` (relative to the project's folder) as a layer; none when it can't be read.
    private func file(folder: String, path: String) -> BuildSettings.Layer? {
        guard let path = contained(path, in: folder) else { return nil }
        var budget = XCConfig.maxFiles
        let values = XCConfig(read: text, contained: contained).values(path, budget: &budget)
        return BuildSettings.Layer(values: values, file: path)
    }

    // MARK: project.xcproj

    private func jsonTargets(_ data: Data, folder: String) -> [Target] {
        guard let project = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else { return [] }
        func layers(_ object: [String: Any], configurations key: String) -> [BuildSettings.Layer] {
            var layers: [BuildSettings.Layer] = []
            if let own = object["build-settings"] as? [String: Any] {
                layers.append(.init(values: BuildSettings.release(own.compactMapValues { $0 as? String })))
            }
            let entries = (object[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            let chosen = entries.first { $0["name"] as? String == BuildSettings.configuration } ?? entries.last
            if let path = chosen?["file"] as? String, let layer = file(folder: folder, path: path) { layers.append(layer) }
            return layers
        }
        let shared = layers(project, configurations: "configurations")
        return (project["targets"] as? [Any] ?? []).compactMap { entry in
            guard let target = entry as? [String: Any], target["product-type"] as? String == "application",
                  let name = target["name"] as? String else { return nil }
            return Target(name: name, layers: layers(target, configurations: "specialized-configurations") + shared)
        }
    }

    // MARK: Files

    /// The project's file is there and isn't a property list (or JSON).
    func isBroken(project: String) -> Bool {
        if let data = IconImageStore.readRegularFile(root.appending(path: "\(project)/project.xcproj"), max: Self.maxProjectBytes) {
            return (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) == nil
        }
        guard let data = IconImageStore.readRegularFile(root.appending(path: "\(project)/project.pbxproj"), max: Self.maxProjectBytes) else { return false }
        return OpenStepPlist.parse(data) == nil
    }

    /// Git's conflict markers in an Info.plist or xcconfig, which are read by text.
    func hasConflict(_ path: String) -> Bool { text(path).map { "\n\($0)".contains("\n<<<<<<< ") } ?? false }

    private func text(_ path: String) -> String? {
        IconImageStore.readRegularFile(root.appending(path: path), max: Self.maxFileBytes).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// `path` (relative to the repo folder `folder`) as a repo-relative path; nil when absolute or outside the repo.
    private func contained(_ path: String, in folder: String) -> String? {
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\0") else { return nil }
        var parts = folder.split(separator: "/")
        for part in path.split(separator: "/") where part != "." {
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// The `<string>` right after `<key>key</key>` of an XML property list. By text: a parser would recurse as deep as the
    /// file says.
    static func plistString(_ key: String, in text: String) -> String? {
        guard let found = text.range(of: "<key>\(key)</key>") else { return nil }
        let rest = text[found.upperBound...].drop(while: \.isWhitespace)
        guard rest.hasPrefix("<string>"), let end = rest.range(of: "</string>") else { return nil }
        return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")].reduce(String(rest[..<end.lowerBound].dropFirst("<string>".count))) {
            $0.replacingOccurrences(of: $1.0, with: $1.1)
        }
    }
}

/// A target's build settings by layer, strongest first, and `$(VARIABLE)` resolution over them.
struct BuildSettings {
    static let configuration = "Release"
    /// Lookups one `resolve` may spend, and its result's length: settings naming each other can't run away.
    private static let maxLookups = 64
    private static let maxLength = 4096

    struct Layer {
        var values: [String: String]
        /// The repo-relative file they come from; nil for the project's own.
        var file: String?
    }

    var layers: [Layer]

    func lookup(_ key: String) -> (value: String, file: String?)? {
        for layer in layers { if let value = layer.values[key] { return (value, layer.file) } }
        return nil
    }

    /// `raw` with every `$(NAME)` and `${NAME}` replaced; nil when one is unknown, has an operator, or goes round.
    func resolve(_ raw: String) -> String? {
        var budget = Self.maxLookups
        return resolve(raw, budget: &budget)
    }

    private func resolve(_ raw: String, budget: inout Int) -> String? {
        var result = ""
        var rest = Substring(raw)
        while let start = rest.firstIndex(of: "$") {
            result += rest[..<start]
            rest = rest[rest.index(after: start)...]
            guard let open = rest.first, open == "(" || open == "{", let end = rest.firstIndex(of: open == "(" ? ")" : "}") else {
                result += "$"
                continue
            }
            budget -= 1
            guard budget >= 0, let value = lookup(String(rest[rest.index(after: rest.startIndex)..<end]))?.value,
                  let inner = resolve(value, budget: &budget) else { return nil }
            result += inner
            guard result.utf8.count <= Self.maxLength else { return nil }
            rest = rest[rest.index(after: end)...]
        }
        result += rest
        return result.utf8.count <= Self.maxLength ? result : nil
    }

    /// The plain keys, and those only for the Release configuration over them (`KEY[config=Release]`). A key with any other
    /// condition (`sdk`, `arch`) is left out.
    static func release(_ values: [String: String]) -> [String: String] {
        var result = values.filter { !$0.key.contains("[") }
        for (key, value) in values { if let name = releaseKey(key) { result[name] = value } }
        return result
    }

    /// `KEY` of `KEY[config=Release]`; nil for anything else.
    static func releaseKey(_ key: String) -> String? {
        let suffix = "[config=\(configuration)]"
        return key.hasSuffix(suffix) && !key.dropLast(suffix.count).contains("[") ? String(key.dropLast(suffix.count)) : nil
    }
}

/// Reads an xcconfig file and what it includes.
struct XCConfig {
    static let maxFiles = 16
    let read: (String) -> String?
    let contained: (_ path: String, _ folder: String) -> String?

    /// The Release settings of the repo-relative `path`. `budget`: files left to read, so includes going round end.
    func values(_ path: String, budget: inout Int) -> [String: String] {
        BuildSettings.release(raw(path, budget: &budget))
    }

    private func raw(_ path: String, budget: inout Int) -> [String: String] {
        guard budget > 0, let text = read(path) else { return [:] }
        budget -= 1
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let line = (line.range(of: "//").map { line[..<$0.lowerBound] } ?? line).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#include") {
                let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
                guard parts.count >= 3, let file = contained(String(parts[1]), (path as NSString).deletingLastPathComponent) else { continue }
                values.merge(raw(file, budget: &budget)) { $1 }
                continue
            }
            guard let equals = Self.assignment(in: line) else { continue }
            values[line[..<equals].trimmingCharacters(in: .whitespaces)] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        }
        return values
    }

    /// The first `=` outside the key's `[config=…]` conditions.
    private static func assignment(in line: String) -> String.Index? {
        var condition = false
        for index in line.indices {
            switch line[index] {
            case "[": condition = true
            case "]": condition = false
            case "=" where !condition: return index
            default: break
            }
        }
        return nil
    }
}

/// The parts of a `project.pbxproj` a display name needs.
struct PBXProject {
    private let objects: [String: OpenStepPlist]
    private let project: [String: OpenStepPlist]

    init(_ plist: OpenStepPlist) {
        objects = plist["objects"]?.dictionary ?? [:]
        project = (plist["rootObject"]?.string).flatMap { [objects] in objects[$0]?.dictionary } ?? [:]
    }

    /// `config` reads an xcconfig by its path from the project's folder.
    func applicationTargets(config: (String) -> BuildSettings.Layer?) -> [XcodeDisplayName.Target] {
        let folders = folderPaths()
        let shared = layers(of: project, folders: folders, config: config)
        return (project["targets"]?.array ?? []).compactMap { id in
            guard let target = object(id.string), target["isa"]?.string == "PBXNativeTarget",
                  target["productType"]?.string == "com.apple.product-type.application", let name = target["name"]?.string else { return nil }
            return XcodeDisplayName.Target(name: name, layers: layers(of: target, folders: folders, config: config) + shared)
        }
    }

    private func object(_ id: String?) -> [String: OpenStepPlist]? { id.flatMap { objects[$0]?.dictionary } }

    private func layers(
        of owner: [String: OpenStepPlist], folders: [String: String], config: (String) -> BuildSettings.Layer?
    ) -> [BuildSettings.Layer] {
        let list = object(owner["buildConfigurationList"]?.string)?["buildConfigurations"]?.array ?? []
        let configurations = list.compactMap { object($0.string) }
        guard let chosen = configurations.first(where: { $0["name"]?.string == BuildSettings.configuration }) ?? configurations.last else { return [] }
        var layers = [BuildSettings.Layer(values: BuildSettings.release((chosen["buildSettings"]?.dictionary ?? [:]).compactMapValues(\.string)))]
        // A file in the project, or (a folder Xcode follows) a path below one.
        let path: String? = if let reference = chosen["baseConfigurationReference"]?.string {
            folders[reference]
        } else if let anchor = chosen["baseConfigurationReferenceAnchor"]?.string, let below = chosen["baseConfigurationReferenceRelativePath"]?.string {
            folders[anchor].map { $0.isEmpty ? below : "\($0)/\(below)" }
        } else {
            nil
        }
        if let layer = path.flatMap(config) { layers.append(layer) }
        return layers
    }

    /// Every file's and group's path from the project's folder, by id. Walked from the main group, each once.
    private func folderPaths() -> [String: String] {
        guard let main = project["mainGroup"]?.string else { return [:] }
        var paths: [String: String] = [:]
        var queue = [(id: main, parent: "")]
        while let (id, parent) = queue.popLast() {
            guard paths[id] == nil, let entry = object(id) else { continue }
            let own = entry["path"]?.string ?? ""
            let path = switch entry["sourceTree"]?.string {
            case "SOURCE_ROOT"?: own
            case "<group>"?, nil: [parent, own].filter { !$0.isEmpty }.joined(separator: "/")
            default: "/" // Outside the project: `contained` refuses what is below it.
            }
            // A chain of groups can't grow a path without end.
            guard path.utf8.count <= 4096 else { continue }
            paths[id] = path
            queue += (entry["children"]?.array ?? []).compactMap(\.string).map { ($0, path) }
        }
        return paths
    }
}
