import Foundation
import PercolatorProtocol

/// Turns the configured `appearance.icon` into what clients display (`ProjectSettings.resolvedIcon`, #133).
struct IconResolver {
    /// A symbol passing `IconSymbolRule` and an emoji passing `EmojiRule` stay (else nil + issue); an image goes through the image rules (invalid: nil +
    /// issue); nil stays nil (clients show their default). The image token is `<path>:<mtime epoch ms>:<size>`, so a client refetches when the file changed.
    func resolve(_ icon: ProjectIcon?, root: URL?) -> (resolved: ResolvedProjectIcon?, issues: [ConfigIssue]) {
        switch icon {
        case nil:
            return (nil, [])
        case .symbol(let name)?:
            guard IconSymbolRule.isValid(name) else {
                let message = #""appearance.icon" symbol isn't a non-empty name of at most \#(IconSymbolRule.maxBytes) bytes without control characters; ignored"#
                return (nil, [ConfigIssue(file: ConfigLoader.userSettingsSource, message: message)])
            }
            return (.symbol(name), [])
        case .emoji(let emoji)?:
            var issues: [ConfigIssue] = []
            let valid = ConfigLoader.validatedIcon(icon, repositoryRoot: root, file: ConfigLoader.userSettingsSource, issues: &issues) != nil
            return (valid ? .emoji(emoji) : nil, issues)
        case .image(let path)?:
            var issues: [ConfigIssue] = []
            guard ConfigLoader.validatedIcon(icon, repositoryRoot: root, file: ConfigLoader.userSettingsSource, issues: &issues) != nil,
                  let root else { return (nil, issues) }
            return (Self.image(path, root: root), issues)
        }
    }

    /// The detected icon (#902), nil once its file no longer passes the image rules. An Icon Composer bundle isn't rendered
    /// here (every settings refresh asks): its token follows `icon.json` and the assets, and `project.iconImage` renders it.
    func resolve(detected icon: DetectedIcon?, root: URL) -> ResolvedProjectIcon? {
        guard let icon else { return nil }
        guard IconComposerRenderer.isBundlePath(icon.path) else { return Self.image(icon.path, root: root) }
        guard let token = Self.bundleToken(icon.path, root: root) else { return nil }
        return .image(path: icon.path, token: token)
    }

    /// `<path>:<newest mtime epoch ms>`; nil without a regular `icon.json` inside the root.
    private static func bundleToken(_ path: String, root: URL) -> String? {
        let bundle = root.appending(path: path).canonicalized
        let base = root.canonicalized.pathComponents
        guard !path.hasPrefix("/"), bundle.pathComponents.count > base.count, bundle.pathComponents.starts(with: base) else { return nil }
        func modified(_ url: URL) -> Int64? {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec) / 1_000_000
        }
        guard var newest = modified(bundle.appending(path: IconComposerRenderer.manifestName)) else { return nil }
        let assets = FileManager.default.enumerator(
            at: bundle.appending(path: IconComposerRenderer.assetsName), includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants])
        for _ in 0..<IconComposerRenderer.maxLayers {
            guard let asset = assets?.nextObject() as? URL else { break }
            newest = max(newest, modified(asset) ?? 0)
        }
        return "\(path):\(newest)"
    }

    static func image(_ path: String, root: URL) -> ResolvedProjectIcon? {
        guard case .success(let file) = ConfigLoader.checkedIconImage(path, repositoryRoot: root) else { return nil }
        return .image(path: path, token: token(path, file))
    }

    /// `<path>:<mtime epoch ms>:<size>`.
    static func token(_ path: String, _ file: CheckedIconImage) -> String {
        let millis = Int64(((file.modified ?? .distantPast).timeIntervalSince1970 * 1000).rounded(.down))
        return "\(path):\(millis):\(file.size)"
    }
}
