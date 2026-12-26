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
