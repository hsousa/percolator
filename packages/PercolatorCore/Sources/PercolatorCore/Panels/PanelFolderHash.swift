import CryptoKit
import Darwin
import Foundation

/// What a project panel's approval pins (ADR 0050, ADR 0007 style): one SHA-256 over every entry of its folder, so any
/// change (a file's bytes, its execute bit, a new or removed file, a symlink's target) asks the person again. Symlinks
/// are hashed as their target text, never followed. Finder's `.DS_Store` is skipped. Blocking: run it off the cooperative pool.
enum PanelFolderHash {
    static let maxEntries = 2_000
    static let maxBytes = 32 * 1024 * 1024

    enum Failure: Error, Equatable {
        case unreadable(String)
        case tooLarge
    }

    /// Lowercase hex. Throws when the folder (or an entry) can't be read, or it holds more than `maxEntries` entries or
    /// `maxBytes` of file contents.
    static func hash(of folder: URL) throws(Failure) -> String {
        var entries: [(path: String, line: Data)] = []
        var bytes = 0
        try walk(folder.path, relative: "", entries: &entries, bytes: &bytes)
        var hasher = SHA256()
        for entry in entries.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) { hasher.update(data: entry.line) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func walk(_ directory: String, relative: String, entries: inout [(path: String, line: Data)], bytes: inout Int) throws(Failure) {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory)
        } catch {
            throw .unreadable(relative.isEmpty ? "." : relative)
        }
        for name in names where name != ".DS_Store" {
            let path = relative.isEmpty ? name : "\(relative)/\(name)"
            let absolute = "\(directory)/\(name)"
            guard entries.count < maxEntries else { throw .tooLarge }
            var info = stat()
            guard lstat(absolute, &info) == 0 else { throw .unreadable(path) }
            let mode = String(info.st_mode & 0o7777, radix: 8)
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                entries.append((path, line("d", path, mode, "")))
                try walk(absolute, relative: path, entries: &entries, bytes: &bytes)
            case S_IFLNK:
                guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: absolute) else { throw .unreadable(path) }
                entries.append((path, line("l", path, mode, target)))
            case S_IFREG:
                bytes += Int(info.st_size)
                guard bytes <= maxBytes else { throw .tooLarge }
                guard let contents = FileManager.default.contents(atPath: absolute) else { throw .unreadable(path) }
                let digest = SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
                entries.append((path, line("f", path, mode, digest)))
            default:
                // A FIFO or socket: its presence counts, it has no contents to read.
                entries.append((path, line("o", path, mode, "")))
            }
        }
    }

    /// One entry, NUL-separated so no path or target can forge another entry.
    private static func line(_ kind: String, _ path: String, _ mode: String, _ value: String) -> Data {
        Data("\(kind)\0\(path)\0\(mode)\0\(value)\n".utf8)
    }
}
