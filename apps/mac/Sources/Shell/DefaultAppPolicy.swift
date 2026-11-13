import AppKit
import Darwin
import UniformTypeIdentifiers

/// Open in Default App's gate (#522, ADR 0007): only a plain document opens, judged after resolving symlinks and Finder
/// aliases. An allow-list, never a deny-list: an unknown type (extensionless, `.fileloc`, `.jar`, `.dmg`, `.mobileconfig`)
/// could run, so it is refused (Copy Path and Reveal stay). A plain document is still refused when its default app runs
/// or installs what it opens (#569, `deniedHandlers`).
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

    /// Default apps that run, install or import what they open (#569): terminals, script runners, installers, profile and
    /// keychain importers, Disk Image Mounter. A plain document claimed by one of them is refused.
    static let deniedHandlers: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
        "com.apple.ScriptEditor2", "com.apple.Automator", "org.python.PythonLauncher", "com.apple.JarLauncher",
        "com.apple.shortcuts", "com.apple.installer", "com.apple.keychainaccess", "com.apple.DiskImageMounter",
        "com.apple.systempreferences",
    ]

    /// The bundle id of the app the file opens in (nil: none, macOS then asks which app).
    static func defaultHandler(_ url: URL) -> String? {
        NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    /// `target(for:)` off the caller's actor (it reads file metadata).
    @concurrent static func check(
        _ url: URL, handler: @Sendable (URL) -> String? = defaultHandler
    ) async -> URL? { target(for: url, handler: handler) }

    /// The file to hand to its default app (every link in the path resolved), or nil: a control character in the path,
    /// missing, not a regular file (folders, bundles), any execute bit, not a plain document, or a default app in
    /// `deniedHandlers` (`handler`: the resolved file's default app bundle id).
    static func target(for url: URL, handler: (URL) -> String? = defaultHandler) -> URL? {
        guard !url.path(percentEncoded: false).unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              let resolved = resolve(url),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .contentTypeKey]),
              values.isRegularFile == true, values.isPackage != true,
              let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path(percentEncoded: false)),
              let permissions = attributes[.posixPermissions] as? NSNumber, permissions.intValue & 0o111 == 0,
              let type = values.contentType, isPlainDocument(type),
              handler(resolved).map({ !deniedHandlers.contains($0) }) ?? true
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
