import Foundation
import PercolatorProtocol

/// Reads a project's name and icon from its files (#902): no model, nothing run, nothing written. The repo is hostile:
/// every read is bounded, of regular files only, and through no symbolic link below the root.
struct ProjectIdentityDetector: Sendable {
    /// Folder levels below the root searched for `*.xcodeproj` and `package.json` (`apps/mac/App.xcodeproj` = 2).
    static let defaultMaxDepth = 3
    static let defaultMaxEntries = 5000
    /// Name sources read at most, nearest the root first.
    static let maxSources = 24
    static let maxPackageBytes = 1_048_576
    /// Icon candidates the best is picked from.
    static let maxIconCandidates = 8
    /// Folders (lowercased) whose apps aren't the project's own.
    static let skippedFolders: Set<String> = [
        "node_modules", "pods", "carthage", "deriveddata", "build", "dist", "out", "target", "vendor", "third_party", "thirdparty", "external",
        "example", "examples", "sample", "samples", "demo", "demos", "test", "tests", "fixtures", "template", "templates"
    ]
    /// Words in an icon's path that mark a build that isn't the released app.
    static let developmentWords: Set<String> = ["dev", "debug", "beta", "alpha", "staging", "nightly", "development", "rc", "canary", "preview"]

    var maxDepth = Self.defaultMaxDepth
    var maxEntries = Self.defaultMaxEntries
    /// The person's home: it and the folders above it aren't searched (too much, and macOS would ask about its private folders).
    var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)

    func detect(root unresolved: URL) -> ProjectDetection {
        let root = unresolved.canonicalized
        guard !isHomeOrAbove(root) else { return ProjectDetection(name: Self.folderName(root)) }
        return ProjectDetection(name: displayName(root) ?? Self.folderName(root), icon: icon(root))
    }

    /// The folder holds dependencies, examples, tests, build output or (hidden) a tool's copies, not the project's own app.
    static func isForeign(_ folder: String) -> Bool {
        folder.hasPrefix(".") && folder != ".github" || skippedFolders.contains(folder.lowercased())
    }

    private func isHomeOrAbove(_ root: URL) -> Bool {
        home.canonicalized.pathComponents.starts(with: root.pathComponents)
    }

    // MARK: Icon

    private func icon(_ root: URL) -> DetectedIcon? {
        let found = IconCandidateFinder(maxCandidates: Self.maxIconCandidates, skipsForeignFolders: true).find(root: root)
        // The finder's best kind wins; within it, the released app's icon before a development build's.
        guard let first = found.first else { return nil }
        let best = found.first { $0.kind == first.kind && !Self.isDevelopment($0.path) } ?? first
        return DetectedIcon(path: best.path, kind: best.kind)
    }

    private static func isDevelopment(_ path: String) -> Bool {
        path.lowercased().split(whereSeparator: { !$0.isLetter }).contains { developmentWords.contains(String($0)) }
    }

    // MARK: Name

    private func displayName(_ root: URL) -> DetectedName? {
        for source in sources(root) {
            let name = switch source.kind {
            case .xcode: XcodeDisplayName(root: root).read(project: source.path)
            case .package: Self.productName(root: root, path: source.path)
            }
            if let name { return name }
        }
        return nil
    }

    /// `productName`, else electron-builder's `build.productName`. `name` is an identifier: never read.
    private static func productName(root: URL, path: String) -> DetectedName? {
        guard let data = IconImageStore.readRegularFile(root.appending(path: path), max: maxPackageBytes),
              let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let name = (package["productName"] as? String).flatMap(cleaned) { return DetectedName(value: name, file: path, key: "productName") }
        let build = package["build"] as? [String: Any]
        return (build?["productName"] as? String).flatMap(cleaned).map { DetectedName(value: $0, file: path, key: "build.productName") }
    }

    /// A name from a file, safe to show; nil when empty, more than one line, or still holding a build variable.
    static func cleaned(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isNewline), !trimmed.contains("$("), !trimmed.contains("${") else { return nil }
        let name = DeviceName.cleaned(trimmed)
        return name.contains(where: { $0.isLetter || $0.isNumber }) ? name : nil
    }

    private struct Source {
        enum Kind: Int { case xcode, package }
        var kind: Kind
        var path: String
        var depth: Int
    }

    /// Breadth-first, so nearest the root first; in one depth Xcode projects before packages, then by path.
    private func sources(_ root: URL) -> [Source] {
        var found: [Source] = []
        var queue: [(path: String, depth: Int)] = [("", 0)]
        var index = 0, visited = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        while index < queue.count, visited < maxEntries {
            let (folder, depth) = queue[index]
            index += 1
            let url = folder.isEmpty ? root : root.appending(path: folder)
            guard let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: keys, options: [.skipsSubdirectoryDescendants], errorHandler: { _, _ in true }
            ) else { continue }
            var folders: [String] = []
            while visited < maxEntries, let entry = enumerator.nextObject() as? URL {
                visited += 1
                let name = entry.lastPathComponent
                let path = folder.isEmpty ? name : "\(folder)/\(name)"
                let values = try? entry.resourceValues(forKeys: Set(keys))
                guard values?.isSymbolicLink != true else { continue }
                guard values?.isDirectory == true else {
                    if name == "package.json" { found.append(Source(kind: .package, path: path, depth: depth)) }
                    continue
                }
                if name.lowercased().hasSuffix(".xcodeproj") {
                    found.append(Source(kind: .xcode, path: path, depth: depth))
                } else if depth < maxDepth, !Self.isForeign(name) {
                    folders.append(path)
                }
            }
            queue += folders.sorted().map { ($0, depth + 1) }
        }
        return Array(found.sorted { ($0.depth, $0.kind.rawValue, $0.path) < ($1.depth, $1.kind.rawValue, $1.path) }.prefix(Self.maxSources))
    }

    // MARK: Folder name

    static func folderName(_ root: URL) -> DetectedName { DetectedName(value: tidied(root.lastPathComponent)) }

    /// `my-app` -> `My App`: `-`, `_` and spaces separate words, and a word without capitals gets one. Words with capitals
    /// (`iOS`, `PetLog`) or dots (`example.com`) stay. A name with no word stays as it is.
    static func tidied(_ folder: String) -> String {
        let clean = DeviceName.cleaned(folder)
        let words = clean.split(whereSeparator: { "-_ ".contains($0) }).map { word in
            word.contains(where: { $0.isUppercase || $0 == "." }) ? String(word) : word.prefix(1).uppercased() + word.dropFirst()
        }
        let name = words.joined(separator: " ")
        return name.contains(where: { $0.isLetter || $0.isNumber }) ? name : folder
    }
}
