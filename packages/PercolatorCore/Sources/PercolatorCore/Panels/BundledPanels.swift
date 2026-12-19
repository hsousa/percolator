import Foundation
import os

/// The panels Percolator ships (#1433, ADR 0053): plain panel folders (`panel.json` + a JavaScript file the script
/// runner runs), kept in the repo at `packages/PercolatorCore/BundledPanels` and copied into the app
/// (`Contents/Resources/bundled-panels`). The daemon mirrors them into `<home>/bundled-panels` at start (`install`, only
/// bytes that differ), so Reveal Source and Customize see the same files a person would write. The home folder is the
/// daemon's: anything in it that isn't a shipped file is removed.
enum BundledPanels {
    /// The folder name beside the daemon and in the home folder.
    static let folderName = "bundled-panels"
    /// Files per panel and bytes per file a shipped folder may hold (only regular files, no subfolders).
    static let maxFiles = 32
    static let maxFileBytes = 1024 * 1024
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "panels")

    /// The shipped folder: the app's `Contents/Resources` from the daemon in `Contents/Helpers` (data never sits among
    /// nested code), else, in a debug build, the source tree (`swift run`, tests).
    static func source(in directories: [URL] = BundledExecutable.candidateDirectories()) -> URL? {
        let shipped = directories
            .map { $0.deletingLastPathComponent().appending(path: "Resources/\(folderName)", directoryHint: .isDirectory) }
            .first(where: PanelCatalog.isRealDirectory)
        #if DEBUG
        return shipped ?? (PanelCatalog.isRealDirectory(sourceTree) ? sourceTree : nil)
        #else
        return shipped
        #endif
    }

    #if DEBUG
    /// `packages/PercolatorCore/BundledPanels` from this file's place in the source tree.
    static let sourceTree = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "BundledPanels", directoryHint: .isDirectory)
    #endif

    /// The bundled root for the catalog: the installed folder when there is a shipped one, else nil (and a folder left
    /// by a build that had one is removed). A failed write is logged: no bundled panels.
    static func root(paths: PercolatorPaths, source: URL?) -> URL? {
        let folder = paths.bundledPanels
        guard let source else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        do {
            try install(from: source, in: folder)
            return folder
        } catch {
            logger.error("Installing the bundled panels failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The shipped panels: every real subfolder of `source` holding a `panel.json`, sorted by name.
    static func names(in source: URL) -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []
        return entries.filter { name in
            let folder = source.appending(path: name, directoryHint: .isDirectory)
            return !name.hasPrefix(".") && PanelCatalog.isRealDirectory(folder)
                && FileManager.default.fileExists(atPath: folder.appending(path: PanelManifest.fileName).path)
        }.sorted()
    }

    /// Mirrors each shipped panel's regular files into `folder/<name>/`, writing only files whose bytes differ, and
    /// removes every other entry (never following a symlink, `folder` itself included); returns the panels written to,
    /// sorted. A panel that can't be installed (too many or too big files, a failed write) is logged and left out, never
    /// the others; only a folder that can't be made throws.
    @discardableResult
    static func install(from source: URL, in folder: URL) throws -> [String] {
        if !PanelCatalog.isRealDirectory(folder) { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let shipped = names(in: source)
        try removeEntries(in: folder, except: Set(shipped))
        var written: [String] = []
        for name in shipped {
            let to = folder.appending(path: name, directoryHint: .isDirectory)
            do {
                if try mirror(source.appending(path: name, directoryHint: .isDirectory), to: to) { written.append(name) }
            } catch {
                logger.error("Installing the bundled panel \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                try? FileManager.default.removeItem(at: to)
            }
        }
        return written
    }

    /// One panel's files into `to`; true when any was written.
    private static func mirror(_ from: URL, to: URL) throws -> Bool {
        let files = try regularFiles(in: from)
        if !PanelCatalog.isRealDirectory(to) {
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        }
        try removeEntries(in: to, except: Set(files.keys))
        var changed = false
        for (file, data) in files.sorted(by: { $0.key < $1.key }) {
            let target = to.appending(path: file, directoryHint: .notDirectory)
            if (try? Data(contentsOf: target)) == data, !isSymlink(target) { continue }
            try? FileManager.default.removeItem(at: target)
            try data.write(to: target, options: .atomic)
            changed = true
        }
        return changed
    }

    /// A shipped panel's files by name; a subfolder or symlink in it is skipped, too many or too big is an error.
    private static func regularFiles(in folder: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name != ".DS_Store" {
            let file = folder.appending(path: name, directoryHint: .notDirectory)
            let type = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType
            guard type == .typeRegular else { continue }
            let data = try Data(contentsOf: file)
            guard files.count < maxFiles, data.count <= maxFileBytes else {
                throw CocoaError(.fileReadTooLarge, userInfo: [NSFilePathErrorKey: file.path])
            }
            files[name] = data
        }
        return files
    }

    private static func removeEntries(in folder: URL, except kept: Set<String>) throws {
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !kept.contains(entry) {
            try FileManager.default.removeItem(at: folder.appending(path: entry, directoryHint: .notDirectory))
        }
    }

    private static func isSymlink(_ url: URL) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}
