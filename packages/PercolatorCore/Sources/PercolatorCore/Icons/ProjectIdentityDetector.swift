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

    /// `current`: what was found before. Its icon is kept while it is as good as what is found now (`icon`), its name while
    /// the file it came from is there but broken (`isBroken`).
    func detect(root unresolved: URL, keeping current: ProjectDetection? = nil) -> ProjectDetection {
        let root = unresolved.canonicalized
        guard !isHomeOrAbove(root) else { return ProjectDetection(name: Self.folderName(root)) }
        let sources = sources(root)
        var name = displayName(root, sources: sources) ?? Self.folderName(root)
        if let used = current?.name, used != name, Self.isBroken(used, sources: sources, root: root) { name = used }
        return ProjectDetection(name: name, icon: icon(root, keeping: current?.icon))
    }

    /// Like `detect`, nil when the folder can't be read, before or after: an unmounted disk or a folder macOS guards says
    /// nothing about the project.
    func detectIfReadable(root: URL, keeping current: ProjectDetection?) -> ProjectDetection? {
        func isReadable() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil }
        guard isReadable() else { return nil }
        let found = detect(root: root, keeping: current)
        return isReadable() ? found : nil
    }

    /// The folder holds dependencies, examples, tests, build output or (hidden) a tool's copies, not the project's own app.
    static func isForeign(_ folder: String) -> Bool {
        folder.hasPrefix(".") && folder != ".github" || skippedFolders.contains(folder.lowercased())
    }

    /// Another branch's checkout (`git worktree add`) inside the project: a session's work, not the project's (#1729). A
    /// submodule's `.git` file points into `modules/` instead.
    static func isLinkedWorktree(_ folder: URL) -> Bool {
        guard let data = IconImageStore.readRegularFile(folder.appending(path: ".git"), max: 4096) else { return false }
        // `<git directory>/worktrees/<id>`; a submodule's is `modules/<path>`, whatever its path.
        let parts = gitDirectory(named: data)?.split(separator: "/") ?? []
        return parts.count > 2 && parts[parts.count - 2] == "worktrees" && parts[parts.count - 3] != "modules"
    }

    /// The path in a `.git` file (`gitdir: <path>`), as written.
    private static func gitDirectory(named data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        return text.hasPrefix("gitdir:") ? text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// A merge, rebase or cherry-pick is stopped halfway in the project folder: its files hold conflict markers.
    static func isMidGitOperation(_ root: URL) -> Bool {
        var git = root.appending(path: ".git")
        // A submodule's or a linked worktree's own.
        if let data = IconImageStore.readRegularFile(git.canonicalized, max: 4096), let path = gitDirectory(named: data) {
            git = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appending(path: path)
        }
        return ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"].contains {
            FileManager.default.fileExists(atPath: git.appending(path: $0).path)
        }
    }

    /// Whether a change at `path` may change what `detect` finds in `root` (canonical, as FSEvents reports both). A moved
    /// folder reports only itself, so the project folder's own commits and checkouts (`.git/logs/HEAD`) count too; a linked
    /// worktree's live elsewhere in `.git`.
    static func isSource(_ path: String, root: String) -> Bool {
        guard path.hasPrefix(root + "/") else { return false }
        let relative = path.dropFirst(root.count + 1)
        if relative == ".git/HEAD" || relative == ".git/logs/HEAD" { return true }
        var folders = relative.split(separator: "/").map(String.init)
        guard let name = folders.popLast()?.lowercased(), isSourceName(name, folders: folders, root: root) else { return false }
        return !folders.contains(where: isForeign)
    }

    private static func isSourceName(_ name: String, folders: [String], root: String) -> Bool {
        let folder = folders.last?.lowercased() ?? ""
        if ["package.json", "index.html"].contains(name) { return true }
        switch (name as NSString).pathExtension {
        case "pbxproj", "xcproj", "xcodeproj", "xcconfig", "plist", "appiconset", "icon": return true
        case let type where ConfigLoader.iconImageExtensions.contains(type):
            // A page's icon link names any image, mostly at the root or under `public`.
            if folders.isEmpty || folders.first == "public" { return true }
            if folder.hasSuffix(".appiconset") || folder.hasPrefix("mipmap-") { return true }
            return ["icon", "logo"].contains(where: name.contains) || name.hasPrefix((root as NSString).lastPathComponent.lowercased())
        case "json": return folder.hasSuffix(".appiconset") || folder.hasSuffix(".icon")
        default: return false
        }
    }

    private func isHomeOrAbove(_ root: URL) -> Bool {
        home.canonicalized.pathComponents.starts(with: root.pathComponents)
    }

    // MARK: Icon

    private func icon(_ root: URL, keeping current: DetectedIcon?) -> DetectedIcon? {
        let found = IconCandidateFinder(maxCandidates: Self.maxIconCandidates, skipsForeignFolders: true).find(root: root)
        // The finder's best kind wins; within it, the released app's icon before a development build's.
        guard let first = found.first else { return nil }
        let best = found.first { $0.kind == first.kind && !Self.isDevelopment($0.path) } ?? first
        if let current, current.kind == best.kind, let kept = Self.kept(current, found: found, root: root),
           Self.isDevelopment(best.path) || !Self.isDevelopment(kept) {
            return DetectedIcon(path: kept, kind: current.kind)
        }
        return DetectedIcon(path: best.path, kind: best.kind)
    }

    /// Candidates of these kinds rank by name alone, so one more file in the repo (`add-icon.png`, `AppIcon-Blue`) would
    /// take over from the icon in use: that one stays while it is there. An asset catalog's image is the one its set names
    /// now. Nil for the kinds ranked by what they say (a page's links, sizes).
    private static func kept(_ current: DetectedIcon, found: [IconCandidate], root: URL) -> String? {
        switch current.kind {
        case .file: !isInForeignFolder(current.path, root: root) && IconResolver.image(current.path, root: root) != nil ? current.path : nil
        case .iconComposer:
            if !isInForeignFolder(current.path, root: root), case .success = IconComposerRenderer().render(current.path, repositoryRoot: root) {
                current.path
            } else { nil }
        case .xcodeAppIcon:
            found.first {
                $0.kind == .xcodeAppIcon && ($0.path as NSString).deletingLastPathComponent == (current.path as NSString).deletingLastPathComponent
            }?.path
        case .android, .web: nil
        }
    }

    /// Whether a folder on the way to `path` is one the searches leave out.
    private static func isInForeignFolder(_ path: String, root: URL) -> Bool {
        var folder = root
        for name in path.split(separator: "/").dropLast() {
            folder.append(path: String(name))
            if isForeign(String(name)) || isLinkedWorktree(folder) { return true }
        }
        return false
    }

    private static func isDevelopment(_ path: String) -> Bool {
        path.lowercased().split(whereSeparator: { !$0.isLetter }).contains { developmentWords.contains(String($0)) }
    }

    // MARK: Name

    /// The file `name` came from is there and can't be parsed: being edited, or holding conflict markers. That says nothing
    /// about the name; the file gone, or without a name, does.
    private static func isBroken(_ name: DetectedName, sources: [Source], root: URL) -> Bool {
        guard let file = name.file else { return false }
        if (file as NSString).lastPathComponent == "package.json" {
            guard let data = IconImageStore.readRegularFile(root.appending(path: file), max: maxPackageBytes) else { return false }
            return (try? JSONSerialization.jsonObject(with: data)) == nil
        }
        // From an Xcode project, or a file it names.
        let xcode = XcodeDisplayName(root: root)
        return xcode.hasConflict(file) || sources.contains { $0.kind == .xcode && xcode.isBroken(project: $0.path) }
    }

    private func displayName(_ root: URL, sources: [Source]) -> DetectedName? {
        for source in sources {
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
                } else if depth < maxDepth, !Self.isForeign(name), !Self.isLinkedWorktree(entry) {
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
