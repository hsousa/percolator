import Foundation
import ImageIO
import PercolatorProtocol

/// Lists the images in a repo that could be its icon (`project.iconCandidates`, #133), ranked: Xcode AppIcon sets ->
/// Icon Composer bundles -> Android launcher icons -> web favicons -> generic files. Every flat candidate passes
/// `ConfigLoader.checkedIconImage`, every bundle must render (`IconComposerRenderer`); a failing one is skipped. The
/// same file (by real path) is listed once, at its best rank; at most `maxCandidates`. Within a kind: the released app's
/// before a development build's, the nearest to the project itself (`ProjectPathRules.partDepth`), the larger.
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
    /// Folders a site serves as its root, where a plain `icon.png` is the site's.
    static let servedFolders: Set<String> = ["public", "static"]
    /// Icon links read from one page.
    static let maxIconLinks = 64
    /// Pixels a side past which larger is no better; a vector image counts as this.
    static let fullSide = 256
    /// Images of a kind read for their size.
    static let maxMeasured = 256
    /// Folders (any of the path's, lowercased) whose PNG/SVGs named like an icon are candidates.
    static let fileFolders: Set<String> = ["resources", "assets", "brand", "images", "art"]
    /// Folders whose direct PNG/SVGs named like an icon are candidates ("" = the root).
    static let fileRoots: Set<String> = ["", ".github", "docs"]
    static let flatExtensions: Set<String> = ["png", "svg"]

    /// Folder levels below the root searched, entries read in all (the I/O bound), and the answer's length.
    let maxDepth: Int
    let maxEntries: Int
    let maxCandidates: Int
    /// Only what is surely the project's own, `maxCandidates` of each kind: detection picks with nobody looking, so it
    /// leaves out foreign folders (`ProjectPathRules.isForeign`), linked worktrees, masks and files whose name says another
    /// thing's icon. The person's own search lists everything.
    let forDetection: Bool

    init(
        maxDepth: Int = Self.defaultMaxDepth, maxEntries: Int = Self.defaultMaxEntries, maxCandidates: Int = Self.defaultMaxCandidates,
        forDetection: Bool = false
    ) {
        self.forDetection = forDetection
        self.maxDepth = maxDepth
        self.maxEntries = maxEntries
        self.maxCandidates = maxCandidates
    }

    /// A candidate and its shorter side in pixels, at most `fullSide` (0 when unknown; app icons aren't measured).
    struct Found {
        var candidate: IconCandidate
        var side: Int
    }

    /// `names`: more names a generic file may start with besides the root folder's (the project's name).
    func find(root: URL, names: [String] = []) -> [IconCandidate] { ranked(root: root, names: names).map(\.candidate) }

    func ranked(root unresolved: URL, names: [String] = []) -> [Found] {
        // Canonical, so the no-symlink-in-any-component reads below judge only what is below the root.
        let root = unresolved.canonicalized
        let projectNames = [root.lastPathComponent] + names
        let rules = ProjectPathRules(projectNames: projectNames)
        // Folders by the root's name alone, as `ProjectIdentityDetector.isSource` judges them.
        let found = scan(root, rules: ProjectPathRules(projectNames: [root.lastPathComponent]))
        var list = Collector(root: root, limit: maxCandidates, isPerKind: forDetection)
        for set in rankedAppIcons(found.appIconSets, rules: rules) { xcode(set, root: root, into: &list) }
        for bundle in rankedAppIcons(found.bundles, rules: rules) where !list.isFull(.iconComposer) { list.add(bundle, kind: .iconComposer) }
        android(found.mipmaps, rules: rules, into: &list)
        web(root: root, files: found.files, rules: rules, into: &list)
        generic(found.files, root: root, prefixes: Set(projectNames.map { $0.lowercased() }.filter { !$0.isEmpty }), rules: rules, into: &list)
        return list.found
    }

    // MARK: Collect

    private struct Collector {
        let root: URL
        let limit: Int
        /// The limit is each kind's own, so many of one don't hide another.
        let isPerKind: Bool
        var found: [Found] = []
        var seen: Set<String> = []

        func isFull(_ kind: IconCandidateKind) -> Bool { (isPerKind ? found.count { $0.candidate.kind == kind } : found.count) >= limit }

        /// Adds `path` when valid and not listed yet; true when valid (listed now or before), so callers stop at the
        /// first valid choice of a group.
        @discardableResult
        mutating func add(_ path: String, kind: IconCandidateKind, side: Int = 0) -> Bool {
            guard !isFull(kind) else { return true }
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
            found.append(Found(candidate: IconCandidate(path: path, kind: kind, token: token), side: side))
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
    private func scan(_ root: URL, rules: ProjectPathRules) -> Scan {
        var result = Scan()
        var queue: [(path: String, depth: Int)] = [("", 0)]
        var visited = 0
        var index = 0
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let isRepository = ProjectIdentityDetector.isRepository(root)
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
                guard !Self.skippedDirectories.contains(name), !(forDetection && (rules.isForeign(name) || ProjectIdentityDetector.isForeignCheckout(entry, rootIsRepository: isRepository))) else { continue }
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

    /// The shorter side of the image in pixels, at most `fullSide`; 0 when it isn't a valid candidate or can't be told.
    private static func side(_ path: String, root: URL) -> Int {
        guard case .success(let file) = ConfigLoader.checkedIconImage(path, repositoryRoot: root) else { return 0 }
        let type = (path as NSString).pathExtension.lowercased()
        if ["svg", "pdf"].contains(type) { return fullSide }
        guard let data = IconImageStore.readRegularFile(file.url.canonicalized, max: ConfigLoader.maxIconImageBytes),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return 0 }
        return min(width, height, fullSide)
    }

    private static func isBefore(_ lhs: [Int], _ rhs: [Int]) -> Bool { lhs.lexicographicallyPrecedes(rhs) }

    /// Sorted by `key` (less first); equals stay in the order given.
    private static func sorted(_ paths: [String], by key: (String) -> [Int]) -> [(path: String, key: [Int])] {
        paths.enumerated().map { (path: $1, key: key($1) + [$0]) }.sorted { isBefore($0.key, $1.key) }
    }

    /// Flat images: masks last, then the released app's, the nearest, the largest, else in the order given. `side` of each.
    private func rankedImages(_ paths: [String], root: URL, rules: ProjectPathRules) -> [(path: String, side: Int)] {
        let kept = forDetection ? paths.filter { !rules.isMask($0) } : paths
        let byName = Self.sorted(kept) { [rules.isMask($0) ? 1 : 0, rules.isDevelopment($0) ? 1 : 0, rules.partDepth($0)] }
        let measured = byName.enumerated().map { index, image in
            (path: image.path, side: index < Self.maxMeasured ? Self.side(image.path, root: root) : 0, key: image.key)
        }
        return measured.sorted { Self.isBefore($0.key.dropLast() + [-$0.side, $0.key[3]], $1.key.dropLast() + [-$1.side, $1.key[3]]) }.map { ($0.path, $0.side) }
    }

    /// App icon sets and bundles: the released app's, the primary one, the nearest, by path.
    private func rankedAppIcons(_ paths: [String], rules: ProjectPathRules) -> [String] {
        Self.sorted(paths.sorted()) { [rules.isDevelopment($0) ? 1 : 0, rules.appIconRank($0), rules.partDepth($0)] }.map(\.path)
    }

    // MARK: Xcode

    /// One per set: the largest PNG its `Contents.json` lists (by size * scale), else the largest PNG file in it.
    private func xcode(_ set: String, root: URL, into list: inout Collector) {
        guard !list.isFull(.xcodeAppIcon) else { return }
        let listed = Self.listedImages(in: root.appending(path: set)).map { Self.join(set, $0) }
        let bySize = Self.pngsBySize(in: root.appending(path: set)).map { Self.join(set, $0) }
        for path in listed + bySize where list.add(path, kind: .xcodeAppIcon) { break }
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
    private func android(_ mipmaps: [(rank: Int, path: String)], rules: ProjectPathRules, into list: inout Collector) {
        let byFolder = Dictionary(grouping: mipmaps, by: { Self.parent($0.path) })
        for (folder, _) in Self.sorted(byFolder.keys.sorted(), by: { [rules.partDepth($0 + "/mipmap-hdpi")] }) where !list.isFull(.android) {
            let ranked = (byFolder[folder] ?? []).sorted { ($0.rank, $0.path) < ($1.rank, $1.path) }
            for mipmap in ranked where list.add("\(mipmap.path)/ic_launcher.png", kind: .android) { break }
        }
    }

    // MARK: Web

    /// `index.html` / `public/index.html` `<link rel=icon|apple-touch-icon>` targets in document order (`/x` tries
    /// `public/x` then `x`), then `favicon*` / `apple-touch-icon*` PNG/SVGs in `public/`, `static/`, `assets/` folders and a
    /// plain `icon*` in the first two (largest number in the name first, then name); ranked by `rankedImages`.
    private func web(root: URL, files: [String], rules: ProjectPathRules, into list: inout Collector) {
        var linked: [String] = []
        for dir in ["", "public"] {
            let index = root.appending(path: Self.join(dir, "index.html"))
            guard let data = IconImageStore.readRegularFile(index, max: Self.maxHTMLBytes),
                  let html = String(data: data, encoding: .utf8) else { continue }
            for href in Self.iconLinks(in: html).prefix(Self.maxIconLinks) {
                let bases = href.hasPrefix("/") ? ["public", ""] : [dir]
                let relative = Self.stripDot(String(href.drop(while: { $0 == "/" })))
                let valid = bases.map { Self.join($0, relative) }.first {
                    if case .success = ConfigLoader.checkedIconImage($0, repositoryRoot: root) { true } else { false }
                }
                if let valid { linked.append(valid) }
            }
        }
        let matches = files.filter { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            let folder = (Self.parent(path) as NSString).lastPathComponent.lowercased()
            guard Self.isFlatImage(name), Self.folderDepth(path) <= Self.maxFileFolderDepth else { return false }
            return Self.webFolders.contains(folder) && Self.webPrefixes.contains(where: { name.hasPrefix($0) })
                || Self.servedFolders.contains(folder) && name.hasPrefix("icon") && rules.isPlainIconName(path)
        }
        let ordered = matches.sorted { lhs, rhs in
            let left = (lhs as NSString).lastPathComponent, right = (rhs as NSString).lastPathComponent
            return (-Self.largestNumber(left), left.lowercased(), lhs) < (-Self.largestNumber(right), right.lowercased(), rhs)
        }
        for image in rankedImages(linked + ordered, root: root, rules: rules) where !list.isFull(.web) {
            list.add(image.path, kind: .web, side: image.side)
        }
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
    /// a number of 1024 or more first, then by name; ranked by `rankedImages`.
    private func generic(_ files: [String], root: URL, prefixes: Set<String>, rules: ProjectPathRules, into list: inout Collector) {
        let matches = files.filter { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            guard Self.isFlatImage(name), name.contains("icon") || name.contains("logo") || prefixes.contains(where: { name.hasPrefix($0) }) else {
                return false
            }
            guard !forDetection || rules.isPlainIconName(path) else { return false }
            let folder = Self.parent(path)
            if Self.fileRoots.contains(folder) { return true }
            return Self.folderDepth(path) <= Self.maxFileFolderDepth
                && folder.split(separator: "/").contains { Self.fileFolders.contains($0.lowercased()) }
        }
        let ordered = matches.sorted { lhs, rhs in
            let left = (lhs as NSString).lastPathComponent, right = (rhs as NSString).lastPathComponent
            let leftLarge = Self.largestNumber(left) >= 1024 ? 0 : 1, rightLarge = Self.largestNumber(right) >= 1024 ? 0 : 1
            return (leftLarge, left.lowercased(), lhs) < (rightLarge, right.lowercased(), rhs)
        }
        for image in rankedImages(ordered, root: root, rules: rules) where !list.isFull(.file) {
            list.add(image.path, kind: .file, side: image.side)
        }
    }
}
