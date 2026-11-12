import Darwin
import Foundation
import UniformTypeIdentifiers

/// Open in Default App's gate (#522, ADR 0007): only a plain document opens, judged after resolving symlinks and Finder
/// aliases. An allow-list, never a deny-list: an unknown type (extensionless, `.fileloc`, `.jar`, `.dmg`, `.mobileconfig`)
/// could run, so it is refused (Copy Path and Reveal stay).
enum DefaultAppPolicy {
    /// Aliases followed before giving up (a loop or a long chain is refused).
    static let maxHops = 8

    /// Plain documents: text, data formats, rich text, PDF, images, audio/video, macro-free office documents.
    static let allowed: [UTType] = [
        .plainText, .json, .yaml, .rtf, .pdf, .image, .audiovisualContent, .spreadsheet, .presentation, .epub,
    ] + [
        "public.toml", "org.openxmlformats.wordprocessingml.document", "com.apple.iwork.pages.sffpages",
        "org.oasis-open.opendocument.text",
    ].compactMap { UTType($0) }

    /// Allowed parents whose children run or load active content: scripts (Python Launcher, Terminal, Script Editor run
    /// them), executables (also macro-enabled Office: `.docm`, `.xlsm`, `.pptm`, `.xlsb`), web pages and SVG (script in a
    /// browser), XML (`.mobileconfig` installs a profile), legacy binary Office files (may carry macros).
    static let denied: [UTType] = [.script, .executable, .html, .svg, .xml, .webArchive, .application, .bundle, .package] + [
        "com.microsoft.word.doc", "com.microsoft.word.dot", "com.microsoft.excel.xls", "com.microsoft.excel.xlt",
        "com.microsoft.powerpoint.ppt", "com.microsoft.powerpoint.pot",
    ].compactMap { UTType($0) }

    static func isPlainDocument(_ type: UTType) -> Bool {
        allowed.contains { type.conforms(to: $0) } && !denied.contains { type.conforms(to: $0) }
    }

    /// `target(for:)` off the caller's actor (it reads file metadata).
    @concurrent static func check(_ url: URL) async -> URL? { target(for: url) }

    /// The file to hand to its default app (every link in the path resolved), or nil: missing, not a regular file
    /// (folders, bundles), any execute bit, or not a plain document.
    static func target(for url: URL) -> URL? {
        guard let resolved = resolve(url),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .contentTypeKey]),
              values.isRegularFile == true, values.isPackage != true,
              let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path(percentEncoded: false)),
              let permissions = attributes[.posixPermissions] as? NSNumber, permissions.intValue & 0o111 == 0,
              let type = values.contentType, isPlainDocument(type)
        else { return nil }
        return resolved
    }

    /// The physical path (`realpath`: symlinks in every component and `..` resolved on disk, as the daemon reads it), then
    /// any Finder alias there followed and resolved again; nil when something can't be resolved or past `maxHops`.
    static func resolve(_ url: URL) -> URL? {
        var current = url
        for _ in 0 ... maxHops {
            guard let real = realPath(current) else { return nil }
            guard let values = try? real.resourceValues(forKeys: [.isAliasFileKey]) else { return nil }
            guard values.isAliasFile == true else { return real }
            guard let next = try? URL(resolvingAliasFileAt: real, options: [.withoutUI, .withoutMounting]) else { return nil }
            current = next
        }
        return nil
    }

    private static func realPath(_ url: URL) -> URL? {
        guard let real = realpath(url.path(percentEncoded: false), nil) else { return nil }
        defer { free(real) }
        return URL(filePath: String(cString: real))
    }
}
