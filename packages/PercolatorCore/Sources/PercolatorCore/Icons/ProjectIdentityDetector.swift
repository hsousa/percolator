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
    /// Icon candidates of each kind the best is picked from.
    static let maxIconCandidates = 8

    var maxDepth = Self.defaultMaxDepth
    var maxEntries = Self.defaultMaxEntries
    /// The person's home: it and the folders above it aren't searched (too much, and macOS would ask about its private folders).
    var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)

    /// `current`: what was found before. Its icon is kept while it is as good as what is found now (`icon`), its name while
    /// the file it came from is there but broken (`isBroken`).
    func detect(root unresolved: URL, keeping current: ProjectDetection? = nil) -> ProjectDetection {
        let root = unresolved.canonicalized
        guard !isHomeOrAbove(root) else { return ProjectDetection(name: Self.folderName(root)) }
        let rules = Self.rules(root.path)
        let sources = sources(root, rules: rules)
        var name = displayName(root, sources: sources, rules: rules) ?? Self.folderName(root)
        if let used = current?.name, used != name, Self.isBroken(used, sources: sources, root: root) { name = used }
        return ProjectDetection(name: name, icon: icon(root, name: name.value, keeping: current?.icon))
    }

    /// Like `detect`, nil when the folder can't be read, before or after: an unmounted disk or a folder macOS guards says
    /// nothing about the project.
    func detectIfReadable(root: URL, keeping current: ProjectDetection?) -> ProjectDetection? {
        func isReadable() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil }
        guard isReadable() else { return nil }
        let found = detect(root: root, keeping: current)
        return isReadable() ? found : nil
    }

    private static func rules(_ root: String) -> ProjectPathRules { ProjectPathRules(projectNames: [(root as NSString).lastPathComponent]) }

    /// Another branch's checkout (`git worktree add`) inside the project: a session's work, not the project's (#1729). A
    /// submodule's `.git` file points into `modules/` instead.
    static func isLinkedWorktree(_ folder: URL) -> Bool {
        guard let data = IconImageStore.readRegularFile(folder.appending(path: ".git"), max: 4096) else { return false }
        // `<git directory>/worktrees/<id>`; a submodule's is `modules/<path>`, whatever its path.
        let parts = gitDirectory(named: data)?.split(separator: "/") ?? []
        return parts.count > 2 && parts[parts.count - 2] == "worktrees" && parts[parts.count - 3] != "modules"
    }

    /// The main checkout of the repository the linked worktree `folder` belongs to, as its `.git` file says; it may be gone.
    /// Nil for a worktree of a bare repository or of a submodule (#1728).
    static func mainCheckout(ofWorktree folder: URL) -> URL? {
        guard let data = IconImageStore.readRegularFile(folder.appending(path: ".git"), max: 4096), let path = gitDirectory(named: data) else { return nil }
        // git can write it relative to the worktree (`worktree.useRelativePaths`).
        let directory = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appending(path: path)).standardizedFileURL
        let common = directory.deletingLastPathComponent().deletingLastPathComponent()
        return common.lastPathComponent == ".git" ? common.deletingLastPathComponent() : nil
    }

    /// `folder`'s `.git` is a bare repository (`core.bare`), so `folder` has no work tree (#1728). False when it can't tell.
    static func isBareRepository(_ folder: URL) -> Bool {
        // With worktrees git can move the setting to `config.worktree`, which wins.
        ["config.worktree", "config"].lazy.compactMap { name in
            IconImageStore.readRegularFile(folder.appending(path: ".git/\(name)"), max: 1 << 18).flatMap { bare(inConfig: String(decoding: $0, as: UTF8.self)) }
        }.first ?? false
    }

    /// The last `bare` in `[core]`; nil without one.
    private static func bare(inConfig text: String) -> Bool? {
        var isCore = false, bare: Bool?
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
            if line.hasPrefix("[") {
                isCore = line.hasPrefix("[core]")
            } else if isCore {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                // A key alone means true.
                if parts.first == "bare" { bare = parts.count == 1 || ["true", "yes", "on", "1"].contains(parts[1]) }
            }
        }
        return bare
    }

    /// `folder` has a `.git` file or folder of its own.
    static func isRepository(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: ".git").path, &info) == 0
    }

    /// A checkout inside the project whose name and icon aren't the project's: a linked worktree, and in a project folder
    /// that isn't a repository any repository (#1727: one of several must not name the folder around them).
    static func isForeignCheckout(_ folder: URL, rootIsRepository: Bool) -> Bool {
        rootIsRepository ? isLinkedWorktree(folder) : isRepository(folder)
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
        return !folders.contains(where: rules(root).isForeign)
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

    /// App icons before Android's, then favicons and image files together.
    private static func tier(_ kind: IconCandidateKind) -> Int {
        switch kind {
        case .xcodeAppIcon, .iconComposer: 0
        case .android: 1
        case .web, .file: 2
        }
    }

    private func icon(_ root: URL, name: String, keeping current: DetectedIcon?) -> DetectedIcon? {
        // The name found ranks only: a file named after it alone isn't a candidate, `isSource` wouldn't notice it.
        let rules = Self.rules(root.path).adding(name)
        let found = IconCandidateFinder(maxCandidates: Self.maxIconCandidates, forDetection: true).ranked(root: root)
        // The finder ranks within a kind; here the kinds meet. Equals keep the finder's order.
        func rank(_ item: IconCandidateFinder.Found) -> [Int] {
            let path = item.candidate.path, kind = item.candidate.kind
            return [Self.tier(kind), rules.isDevelopment(path) ? 1 : 0, Self.tier(kind) == 0 ? rules.appIconRank(Self.appIcon(path, kind)) : 0,
                    rules.partDepth(path), -item.side]
        }
        guard let best = found.enumerated().min(by: { (rank($0.element) + [$0.offset]).lexicographicallyPrecedes(rank($1.element) + [$1.offset]) })?
            .element.candidate else { return nil }
        // A set and a bundle are equally the app's: neither takes over from the other.
        if let current, current.kind == best.kind || Self.tier(current.kind) == 0 && Self.tier(best.kind) == 0,
           let kept = Self.kept(current, found: found.map(\.candidate), root: root),
           rules.isDevelopment(best.path) || !rules.isDevelopment(kept) {
            return DetectedIcon(path: kept, kind: current.kind)
        }
        return DetectedIcon(path: best.path, kind: best.kind)
    }

    /// What an app icon goes by: the set of an asset catalog's image, a bundle itself.
    private static func appIcon(_ path: String, _ kind: IconCandidateKind) -> String {
        kind == .xcodeAppIcon ? (path as NSString).deletingLastPathComponent : path
    }

    /// Candidates of these kinds rank mostly by name, so one more file in the repo (`icon.png`, `AppIcon-Blue`) would take
    /// over from the icon in use: that one stays while it is there and the rules still allow it. An asset catalog's image is
    /// the one its set names now. Nil for the kinds ranked by what they say (a page's links, sizes).
    private static func kept(_ current: DetectedIcon, found: [IconCandidate], root: URL) -> String? {
        switch current.kind {
        case .file:
            !isInForeignFolder(current.path, root: root) && rules(root.path).isPlainIconName(current.path) && IconResolver.image(current.path, root: root) != nil
                ? current.path : nil
        case .iconComposer:
            if !isInForeignFolder(current.path, root: root), case .success = IconComposerRenderer().render(current.path, repositoryRoot: root) {
                current.path
            } else { nil }
        case .xcodeAppIcon:
            found.first { $0.kind == .xcodeAppIcon && appIcon($0.path, $0.kind) == appIcon(current.path, current.kind) }?.path
        case .android, .web: nil
        }
    }

    /// Whether a folder on the way to `path` is one the searches leave out.
    private static func isInForeignFolder(_ path: String, root: URL) -> Bool {
        let rules = rules(root.path), isRepository = isRepository(root)
        var folder = root
        for name in path.split(separator: "/").dropLast() {
            folder.append(path: String(name))
            if rules.isForeign(String(name)) || isForeignCheckout(folder, rootIsRepository: isRepository) { return true }
        }
        return false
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

    private func displayName(_ root: URL, sources: [Source], rules: ProjectPathRules) -> DetectedName? {
        for source in sources {
            let name = switch source.kind {
            case .xcode: XcodeDisplayName(root: root).read(project: source.path, rules: rules)
            case .package: Self.productName(root: root, path: source.path)
            }
            if var name {
                name.value = Self.withoutChannel(name.value)
                return name
            }
        }
        return nil
    }

    /// `Goose Alarm (Beta)` -> `Goose Alarm`. Without brackets the word may be the name's own.
    static func withoutChannel(_ name: String) -> String {
        guard let last = name.last, let open = name.lastIndex(of: last == ")" ? "(" : "["), last == ")" || last == "]" else { return name }
        let words = ProjectPathRules.words(String(name[open...]))
        guard !words.isEmpty, words.allSatisfy(ProjectPathRules.developmentWords.contains) else { return name }
        return cleaned(String(name[..<open])) ?? name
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
        /// 1: a development build's.
        var channel: Int
    }

    /// Breadth-first, so nearest the root first; in one depth a development build's last, Xcode projects before packages, then by path.
    private func sources(_ root: URL, rules: ProjectPathRules) -> [Source] {
        var found: [Source] = []
        var queue: [(path: String, depth: Int)] = [("", 0)]
        var index = 0, visited = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let isRepository = Self.isRepository(root)
        func channel(_ path: String) -> Int { rules.isDevelopment(path) ? 1 : 0 }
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
                    if name == "package.json" { found.append(Source(kind: .package, path: path, depth: depth, channel: channel(path))) }
                    continue
                }
                if name.lowercased().hasSuffix(".xcodeproj") {
                    found.append(Source(kind: .xcode, path: path, depth: depth, channel: channel(path)))
                } else if depth < maxDepth, !rules.isForeign(name), !Self.isForeignCheckout(entry, rootIsRepository: isRepository) {
                    folders.append(path)
                }
            }
            queue += folders.sorted().map { ($0, depth + 1) }
        }
        // A sample's Xcode project isn't the project's own; the only one in the root folder is, unless named after the project.
        let isAlone = found.count { $0.kind == .xcode && $0.depth == 0 } == 1
        found.removeAll { source in
            let name = ((source.path as NSString).lastPathComponent as NSString).deletingPathExtension
            return source.kind == .xcode && rules.isSample(name) && !(isAlone && source.depth == 0 && !rules.extendsProjectName(name))
        }
        return Array(found.sorted { ($0.depth, $0.channel, $0.kind.rawValue, $0.path) < ($1.depth, $1.channel, $1.kind.rawValue, $1.path) }.prefix(Self.maxSources))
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
