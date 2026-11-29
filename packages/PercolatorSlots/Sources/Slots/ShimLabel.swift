import CryptoKit
import Foundation
import SlotsClient

/// The history label of a shimmed run (#1006): what costs differently (tool, actions, scheme or package/product,
/// platform, configuration, filters), never paths, device ids or flag order, so one build keeps one
/// `WeightSuggestion.Key`. Reads the filesystem only for what the command leaves implicit (the package or project of
/// `directory`) and to resolve symlinks.
public enum ShimLabel {
    /// A longer list (filters, targets) is cut to `listPrefix` characters plus a hash of the whole of it.
    static let listLimit = 60
    static let listPrefix = 40

    /// `command` = argv with the tool (or `xcrun` running it: same label), run from `directory` in the checkout at `root`;
    /// nil for any other tool.
    public static func make(command: [String], directory: String, root: String) -> String? {
        guard let build = BuildCommand.parse(command) else { return nil }
        let arguments = build.arguments
        let words = switch build.tool {
        case .xcodebuild: xcodebuild(arguments, directory: directory, root: root)
        case .xcrun: [String]()
        case .swift: swift(arguments, directory: directory, root: root)
        }
        return ([build.tool.rawValue] + words).joined(separator: " ")
    }

    /// Flags whose value is the next argument, so a scheme named `test` is never an action.
    static let xcodebuildValueFlags: Set<String> = [
        "-scheme", "-target", "-project", "-workspace", "-configuration", "-destination", "-sdk", "-testPlan", "-only-testing",
        "-skip-testing", "-derivedDataPath", "-resultBundlePath", "-resultStreamPath", "-xcconfig", "-arch", "-toolchain", "-jobs",
        "-xctestrun", "-archivePath", "-exportPath", "-clonedSourcePackagesDirPath", "-testProductsPath",
        "-enableAddressSanitizer", "-enableThreadSanitizer", "-enableUndefinedBehaviorSanitizer", "-enableCodeCoverage",
    ]

    /// Instrumentation that changes what a run costs, named when its flag says `YES`.
    private static let xcodebuildSwitches = [
        ("asan", "-enableAddressSanitizer"), ("tsan", "-enableThreadSanitizer"), ("ubsan", "-enableUndefinedBehaviorSanitizer"),
        ("coverage", "-enableCodeCoverage"),
    ]

    /// `<actions> <scheme | targets | container> <platforms> <configuration> <switches> only:… skip:… plan:…`
    private static func xcodebuild(_ arguments: [String], directory: String, root: String) -> [String] {
        var actions: [String] = []
        var values: [String: [String]] = [:]
        var cursor = arguments[...]
        while let argument = cursor.popFirst() {
            if xcodebuildValueFlags.contains(argument) {
                if let value = cursor.popFirst() { values[argument, default: []].append(value) }
            } else if argument.hasPrefix("-only-testing:") || argument.hasPrefix("-skip-testing:"),
                      let colon = argument.firstIndex(of: ":") {
                values[String(argument[..<colon]), default: []].append(String(argument[argument.index(after: colon)...]))
            } else if ShimPlan.heavyActions.contains(argument) || ShimPlan.cheapActions.contains(argument) {
                if !actions.contains(argument) { actions.append(argument) }
            }
        }
        var words = actions.isEmpty ? ["build"] : actions
        if let scheme = values["-scheme"]?.last {
            words.append(scheme)
        } else if let targets = values["-target"] {
            words.append(list(targets))
        } else if let container = values["-workspace"]?.last ?? values["-project"]?.last ?? values["-xctestrun"]?.last {
            words.append(baseName(container))
        } else if let implicit = implicitProject(directory: directory, root: root) {
            words.append(implicit)
        }
        let platforms = platforms(sdk: values["-sdk"]?.last, destinations: values["-destination"] ?? [])
        if !platforms.isEmpty { words.append(list(platforms)) }
        if let configuration = values["-configuration"]?.last { words.append(configuration) }
        words += xcodebuildSwitches.filter { values[$0.1]?.last == "YES" }.map(\.0)
        for (name, flag) in [("only", "-only-testing"), ("skip", "-skip-testing"), ("plan", "-testPlan")] {
            if let filters = values[flag] { words.append("\(name):\(list(filters))") }
        }
        return words
    }

    private static func baseName(_ path: String) -> String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    /// What `xcodebuild` builds when told nothing: `directory`'s one workspace, else its one project; else the
    /// directory's own name (nil at a checkout's root).
    private static func implicitProject(directory: String, root: String) -> String? {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        for suffix in [".xcworkspace", ".xcodeproj"] {
            let found = entries.filter { $0.hasSuffix(suffix) }
            if found.count == 1 { return baseName(found[0]) }
        }
        return directoryName(WorkspaceIdentity.canonicalPath(directory), root: root)
    }

    /// SDK names, `-sdk` winning over `-destination` (as `BuildState`); a platform with no known SDK keeps its own name
    /// (lowercased, as an SDK's), a destination naming none (`id=`, `name=`) adds nothing.
    private static func platforms(sdk: String?, destinations: [String]) -> [String] {
        if let sdk {
            // A name (`iphonesimulator27.0`) or an SDK's path.
            let name = URL(fileURLWithPath: sdk).lastPathComponent.prefix { !$0.isNumber && $0 != "." }
            return [name.lowercased()]
        }
        return destinations.compactMap { destination in
            if let suffix = BuildState.platformSuffix(sdk: nil, destination: destination) {
                return suffix.isEmpty ? "macosx" : String(suffix.dropFirst())
            }
            return destination.split(separator: ",").lazy.compactMap { pair -> String? in
                let parts = pair.split(separator: "=", maxSplits: 1)
                guard parts.count == 2, parts[0] == "platform" || parts[0] == "generic/platform" else { return nil }
                return parts[1].lowercased()
            }.first
        }
    }

    /// `<subcommand> <package> product:… target:… <configuration> <platform> <switches> sanitize:… filter:… skip:…`
    private static func swift(_ arguments: [String], directory: String, root: String) -> [String] {
        guard let subcommand = arguments.first else { return [] }
        var values: [String: [String]] = [:]
        var switches: Set<String> = []
        var cursor = arguments.dropFirst()
        while let argument = cursor.popFirst(), argument != "--" {
            let (name, inline) = BuildState.split(argument)
            let key: String
            switch name {
            case "--package-path", "-C", "--chdir": key = "package"
            case "-c", "--configuration": key = "configuration"
            case "--triple", "--swift-sdk": key = "platform"
            case "--product": key = "product"
            case "--target": key = "target"
            case "--filter": key = "filter"
            case "--skip": key = "skip"
            case "--sanitize": key = "sanitize"
            case "--build-tests", "--skip-build", "--enable-code-coverage":
                switches.insert(name)
                continue
            // Their value is the tool's own argument, never one of ours.
            case "-Xswiftc", "-Xcc", "-Xcxx", "-Xlinker":
                _ = cursor.popFirst()
                continue
            default: continue
            }
            if let value = inline ?? cursor.popFirst() { values[key, default: []].append(value) }
        }
        var words = [subcommand]
        if let package = packageName(values["package"]?.last, directory: directory, root: root) { words.append(package) }
        for key in ["product", "target"] {
            if let value = values[key]?.last { words.append("\(key):\(value)") }
        }
        // `debug` is the default: spelled out or not, the same build.
        if let configuration = values["configuration"]?.last, configuration != "debug" { words.append(configuration) }
        if let platform = values["platform"]?.last { words.append(platform) }
        words += switches.sorted()
        for key in ["sanitize", "filter", "skip"] {
            if let filters = values[key] { words.append("\(key):\(list(filters))") }
        }
        return words
    }

    /// The package directory's name: `path` (`--package-path`), else where SwiftPM finds the manifest, walking up from
    /// `directory` to `root`.
    private static func packageName(_ path: String?, directory: String, root: String) -> String? {
        if let path { return directoryName(WorkspaceIdentity.canonicalPath(BuildState.absolute(path, from: directory)), root: root) }
        let start = WorkspaceIdentity.canonicalPath(directory), top = WorkspaceIdentity.canonicalPath(root)
        var candidate = start
        while !FileManager.default.fileExists(atPath: WorkspaceIdentity.join(candidate, "Package.swift")) {
            guard candidate != top, candidate != "/", !candidate.isEmpty else { return directoryName(start, root: root) }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
        return directoryName(candidate, root: root)
    }

    /// A canonical directory's name; nil at a checkout's root (ours or another), whose name differs per worktree.
    private static func directoryName(_ path: String, root: String) -> String? {
        if path == WorkspaceIdentity.canonicalPath(root) || WorkspaceIdentity.isCheckoutRoot(path) { return nil }
        return WorkspaceIdentity.name(of: path)
    }

    /// Sorted, deduplicated, comma-separated, kept short.
    private static func list(_ values: [String]) -> String {
        let text = Set(values).sorted().joined(separator: ",")
        guard text.count > listLimit else { return text }
        let hash = SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(text.prefix(listPrefix))…#\(hash)"
    }
}
