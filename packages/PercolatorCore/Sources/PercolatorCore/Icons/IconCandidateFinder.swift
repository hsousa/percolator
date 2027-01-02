import Foundation
import PercolatorProtocol

/// Lists the images in a repo that could be its icon (`project.iconCandidates`, #133), ranked: Xcode AppIcon sets ->
/// Icon Composer bundles -> Android launcher icons -> web favicons -> generic files. Every flat candidate passes
/// `ConfigLoader.checkedIconImage`, every bundle must render (`IconComposerRenderer`); a failing one is skipped. The
/// same file (by real path) is listed once, at its best rank; at most `maxCandidates`.
struct IconCandidateFinder {
    static let skippedDirectories: Set<String> = [".build", "node_modules", "Pods", "DerivedData", ".git"]
    static let defaultMaxDepth = 6
    static let defaultMaxEntries = 5000
    static let defaultMaxCandidates = 24
    /// Path components of an Icon Composer bundle (`a/b/c/X.icon` = 4).
    static let maxBundleDepth = 4
    /// Folder levels above a web or generic file candidate (`website/public/favicon.png` = 2).
    static let maxFileFolderDepth = 3
    /// Android launcher densities, best first.
    static let densities = ["xxxhdpi", "xxhdpi", "xhdpi", "hdpi", "mdpi"]
    static let maxHTMLBytes = 262_144
    static let webFolders: Set<String> = ["public", "static", "assets"]
    static let webPrefixes = ["favicon", "apple-touch-icon"]
    /// Folders (any of the path's, lowercased) whose PNG/SVGs named like an icon are candidates.
    static let fileFolders: Set<String> = ["resources", "assets", "brand", "images", "art"]
    /// Folders whose direct PNG/SVGs named like an icon are candidates ("" = the root).
    static let fileRoots: Set<String> = ["", ".github", "docs"]
    static let flatExtensions: Set<String> = ["png", "svg"]

    /// Folder levels below the root searched, entries read in all (the I/O bound), and the answer's length.
    let maxDepth: Int
    let maxEntries: Int
    let maxCandidates: Int
    /// Leaves out the folders that hold other projects' files (`ProjectIdentityDetector.isForeign`) and linked worktrees: detection picks with
    /// nobody looking, the person's own search lists everything.
    let skipsForeignFolders: Bool

    init(
        maxDepth: Int = Self.defaultMaxDepth, maxEntries: Int = Self.defaultMaxEntries, maxCandidates: Int = Self.defaultMaxCandidates,
        skipsForeignFolders: Bool = false
    ) {
        self.skipsForeignFolders = skipsForeignFolders
        self.maxDepth = maxDepth
        self.maxEntries = maxEntries
        self.maxCandidates = maxCandidates
    }

    /// `names`: more names a generic file may start with besides the root folder's (the project's name).
    func find(root unresolved: URL, names: [String] = []) -> [IconCandidate] {
        // Canonical, so the no-symlink-in-any-component reads below judge only what is below the root.
        let root = unresolved.canonicalized
        let found = scan(root)
        var list = Collector(root: root, limit: maxCandidates)
        xcode(found.appIconSets, root: root, into: &list)
        for bundle in found.bundles.sorted() where !list.isFull { list.add(bundle, kind: .iconComposer) }
        android(found.mipmaps, into: &list)
        web(root: root, files: found.files, into: &list)
        let prefixes = Set(([root.lastPathComponent] + names).map { $0.lowercased() }.filter { !$0.isEmpty })
        generic(found.files, prefixes: prefixes, into: &list)
        return list.candidates
    }

    // MARK: Collect

    private struct Collector {
        let root: URL
        let limit: Int
        var candidates: [IconCandidate] = []
        var seen: Set<String> = []

        var isFull: Bool { candidates.count >= limit }

        /// Adds `path` when valid and not listed yet; true when valid (listed now or before), so callers stop at the
        /// first valid choice of a group.
        @discardableResult
        mutating func add(_ path: String, kind: IconCandidateKind) -> Bool {
            guard !isFull else { return true }
            let token: String
            let real: String
            if kind == .iconComposer {
                guard case .success(let rendered) = IconComposerRenderer().render(path, repositoryRoot: root) else { return false }
                token = rendered.token
                real = root.appending(path: path).canonicalized.path
            } else {
                guard case .success(let file) = ConfigLoader.checkedIconImage(path, repositoryRoot: root) else { return false }
                token = IconResolver.token(path, file)
                real = file.url.canonicalized.path
            }
            guard seen.insert(real).inserted else { return true }
            candidates.append(IconCandidate(path: path, kind: kind, token: token))
            return true
        }
    }

    // MARK: Scan

    private struct Scan {
        var appIconSets: [String] = []
        var bundles: [String] = []
        /// `(density rank, directory)`, rank 0 = best.
        var mipmaps: [(rank: Int, path: String)] = []
        /// Every non-directory entry read (symbolic links to files included), repo-relative.
        var files: [String] = []
    }

    /// Breadth-first, bounded by depth and visited entries; symbolic links to directories aren't followed, and AppIcon
    /// sets, bundles and mipmap folders aren't entered. Each folder is read lazily (`FileManager.enumerator`, no
    /// descent) and only up to the entries left, so a huge folder costs at most the budget; what was read is then taken
    /// in name order.
    private func scan(_ root: URL) -> Scan {
        var result = Scan()
        var queue: [(path: String, depth: Int)] = [("", 0)]
        var visited = 0
        var index = 0
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        while index < queue.count, visited < maxEntries {
            let (dir, depth) = queue[index]
            index += 1
            let url = dir.isEmpty ? root : root.appending(path: dir)
            guard let enumerator = fileManager.enumerator(
                at: url, includingPropertiesForKeys: keys, options: [.skipsSubdirectoryDescendants], errorHandler: { _, _ in true }
            ) else { continue }
            var entries: [URL] = []
            while visited < maxEntries, let entry = enumerator.nextObject() as? URL {
                visited += 1
                entries.append(entry)
            }
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let values = try? entry.resourceValues(forKeys: Set(keys))
                let name = entry.lastPathComponent
                let path = Self.join(dir, name)
                guard values?.isDirectory == true, values?.isSymbolicLink != true else {
                    if values?.isDirectory != true { result.files.append(path) }
                    continue
                }
                guard !Self.skippedDirectories.contains(name), !(skipsForeignFolders && (ProjectIdentityDetector.isForeign(name) || ProjectIdentityDetector.isLinkedWorktree(entry))) else { continue }
                let lowered = name.lowercased()
                if lowered.hasSuffix(".appiconset") {
                    result.appIconSets.append(path)
                } else if IconComposerRenderer.isBundlePath(name) {
                    if depth + 1 <= Self.maxBundleDepth { result.bundles.append(path) }
                } else if name.hasPrefix("mipmap-"), let rank = Self.densities.firstIndex(of: String(name.dropFirst("mipmap-".count))) {
                    result.mipmaps.append((rank, path))
                } else if depth < maxDepth {
                    queue.append((path, depth + 1))
                }
            }
        }
        return result
    }

    private static func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : "\(dir)/\(name)" }

    private static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

    private static func folderDepth(_ path: String) -> Int { path.split(separator: "/").count - 1 }

    private static func isFlatImage(_ name: String) -> Bool { flatExtensions.contains((name as NSString).pathExtension.lowercased()) }

    /// The largest number in the file name (`favicon-512.png` = 512), 0 without one.
    private static func largestNumber(_ name: String) -> Int {
        name.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).compactMap { Int($0.prefix(9)) }.max() ?? 0
    }

    // MARK: Xcode

    /// One per set: the largest PNG its `Contents.json` lists (by size * scale), else the largest PNG file in it.
    private func xcode(_ sets: [String], root: URL, into list: inout Collector) {
        for set in sets.sorted() where !list.isFull {
            let listed = Self.listedImages(in: root.appending(path: set)).map { Self.join(set, $0) }
            let bySize = Self.pngsBySize(in: root.appending(path: set)).map { Self.join(set, $0) }
            for path in listed + bySize where list.add(path, kind: .xcodeAppIcon) { break }
        }
    }

    /// `images[].filename` of the set's `Contents.json` that are PNGs, largest pixel dimension first. Empty when the
    /// file is missing or malformed.
    private static func listedImages(in set: URL) -> [String] {
        guard let data = IconImageStore.readRegularFile(set.appending(path: "Contents.json"), max: maxHTMLBytes),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = object["images"] as? [[String: Any]] else { return [] }
        var scored: [(name: String, pixels: Double)] = []
        for image in images {
            guard let name = image["filename"] as? String, name.lowercased().hasSuffix(".png") else { continue }
            let side = (image["size"] as? String)?.split(separator: "x").first.flatMap { Double($0) } ?? 0
            let scale = (image["scale"] as? String).flatMap { Double($0.dropLast()) } ?? 1
            scored.append((name, side * scale))
        }
        return scored.sorted { ($1.pixels, $0.name) < ($0.pixels, $1.name) }.map(\.name)
    }

    /// The PNGs directly in the set, largest file first.
    private static func pngsBySize(in set: URL) -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: set, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let sized = entries.filter { $0.pathExtension.lowercased() == "png" }.map { url in
            (name: url.lastPathComponent, size: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return sized.sorted { ($1.size, $0.name) < ($0.size, $1.name) }.map(\.name)
    }

    // MARK: Android

    /// One per resource folder (the mipmaps' parent): `ic_launcher.png` of the best density that has a valid one.
    private func android(_ mipmaps: [(rank: Int, path: String)], into list: inout Collector) {
        let byFolder = Dictionary(grouping: mipmaps, by: { Self.parent($0.path) })
        for folder in byFolder.keys.sorted() where !list.isFull {
            let ranked = (byFolder[folder] ?? []).sorted { ($0.rank, $0.path) < ($1.rank, $1.path) }
            for mipmap in ranked where list.add("\(mipmap.path)/ic_launcher.png", kind: .android) { break }
        }
    }

    // MARK: Web

    /// `index.html` / `public/index.html` `<link rel=icon|apple-touch-icon>` targets in document order (`/x` tries
    /// `public/x` then `x`), then `favicon*` / `apple-touch-icon*` PNG/SVGs in `public/`, `static/`, `assets/` folders
    /// (largest number in the name first, then name).
    private func web(root: URL, files: [String], into list: inout Collector) {
        for dir in ["", "public"] {
            let index = root.appending(path: Self.join(dir, "index.html"))
            guard let data = IconImageStore.readRegularFile(index, max: Self.maxHTMLBytes),
                  let html = String(data: data, encoding: .utf8) else { continue }
            for href in Self.iconLinks(in: html) {
                let bases = href.hasPrefix("/") ? ["public", ""] : [dir]
                let relative = Self.stripDot(String(href.drop(while: { $0 == "/" })))
                for base in bases where list.add(Self.join(base, relative), kind: .web) { break }
            }
        }
        let matches = files.filter { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            let folder = Self.parent(path)
            return Self.isFlatImage(name) && Self.webPrefixes.contains(where: { name.hasPrefix($0) })
                && Self.webFolders.contains((folder as NSString).lastPathComponent.lowercased())
                && Self.folderDepth(path) <= Self.maxFileFolderDepth
        }
        let ranked = matches.sorted { lhs, rhs in
            let left = (lhs as NSString).lastPathComponent, right = (rhs as NSString).lastPathComponent
            return (-Self.largestNumber(left), left.lowercased(), lhs) < (-Self.largestNumber(right), right.lowercased(), rhs)
        }
        for path in ranked where !list.isFull { list.add(path, kind: .web) }
    }

    private static func stripDot(_ path: String) -> String { path.hasPrefix("./") ? String(path.dropFirst(2)) : path }

    // `<link>` tags are small and flat; a regex is enough and avoids an HTML parser.
    // swiftlint:disable:next force_try
    private static let linkTag = try! NSRegularExpression(pattern: "<link\\b[^>]*>", options: .caseInsensitive)
    // swiftlint:disable:next force_try
    private static let attribute = try! NSRegularExpression(pattern: "([a-zA-Z][a-zA-Z-]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')")

    /// The local `href`s of `<link rel="icon|apple-touch-icon">` in document order (query and fragment dropped).
    private static func iconLinks(in html: String) -> [String] {
        let whole = NSRange(html.startIndex..., in: html)
        var hrefs: [String] = []
        for tag in linkTag.matches(in: html, range: whole) {
            let text = (html as NSString).substring(with: tag.range)
            var attributes: [String: String] = [:]
            for match in attribute.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let ns = text as NSString
                let value = match.range(at: 2).location != NSNotFound ? ns.substring(with: match.range(at: 2)) : ns.substring(with: match.range(at: 3))
                attributes[ns.substring(with: match.range(at: 1)).lowercased()] = value
            }
            let rels = (attributes["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
            guard rels.contains("icon") || rels.contains("apple-touch-icon"), var href = attributes["href"] else { continue }
            href = String(href.prefix { $0 != "?" && $0 != "#" })
            guard !href.isEmpty, !href.hasPrefix("//"), !href.contains(":") else { continue }
            hrefs.append(href)
        }
        return hrefs
    }

    // MARK: Generic

    /// PNG/SVGs whose name contains `icon` or `logo` or starts with one of `prefixes`, directly in the root, `.github/`
    /// or `docs/`, or anywhere below a `resources|assets|brand|images|art` folder at most three folders deep. Names with
    /// a number of 1024 or more first, then by name.
    private func generic(_ files: [String], prefixes: Set<String>, into list: inout Collector) {
        let matches = files.filter { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            guard Self.isFlatImage(name), name.contains("icon") || name.contains("logo") || prefixes.contains(where: { name.hasPrefix($0) }) else {
                return false
            }
            let folder = Self.parent(path)
            if Self.fileRoots.contains(folder) { return true }
            return Self.folderDepth(path) <= Self.maxFileFolderDepth
                && folder.split(separator: "/").contains { Self.fileFolders.contains($0.lowercased()) }
        }
        let ranked = matches.sorted { lhs, rhs in
            let left = (lhs as NSString).lastPathComponent, right = (rhs as NSString).lastPathComponent
            let leftLarge = Self.largestNumber(left) >= 1024 ? 0 : 1, rightLarge = Self.largestNumber(right) >= 1024 ? 0 : 1
            return (leftLarge, left.lowercased(), lhs) < (rightLarge, right.lowercased(), rhs)
        }
        for path in ranked where !list.isFull { list.add(path, kind: .file) }
    }
}
