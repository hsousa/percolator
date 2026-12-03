import Darwin
import Foundation
import PercolatorProtocol

/// An editor buffer's file I/O (#1168, ADR 0038): blocking, run on `BlockingIO`. Reads and writes open the path with
/// `O_NOFOLLOW_ANY|O_NONBLOCK` (a symlink in any component fails, a FIFO or device never blocks) and judge the file by
/// `fstat` on that descriptor. Writes go in place (never a rename): hard links, xattrs, ACLs, owner and mode survive.
enum EditorDisk {
    static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    enum Read: Sendable, Equatable {
        /// `text` without the BOM.
        case text(String, bom: Bool, stamp: String, writable: Bool)
        /// A regular file the buffer can't hold (too large, binary, not UTF-8).
        case readOnly(EditorReadOnlyReason, stamp: String)
    }

    enum Written: Sendable, Equatable {
        /// `stamp` nil: landed, but the file couldn't be stat'ed after (the next read or write re-stamps it).
        case written(stamp: String?)
        /// The file isn't the one last read (another writer, a rename-over): read it first.
        case changed
        /// Missing, or no longer a regular file.
        case gone
        case denied
        /// Maybe cut short: `stamp` = the file as the failed write left it (nil when unknown).
        case failed(Int32, stamp: String?)
    }

    /// The file at `url` for a buffer. Missing or behind a symlink `notFound`; a folder, FIFO, device or socket
    /// `invalidRequest`; unreadable `permissionDenied`.
    static func read(_ url: URL, path: String) throws(ProtocolError) -> Read {
        let descriptor = try openFile(url, flags: O_RDONLY, path: path)
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw error(errno: errno, path: path) }
        switch info.st_mode & S_IFMT {
        case S_IFREG: break
        case S_IFDIR: throw ProtocolError(code: .invalidRequest, message: "\(path) is a folder")
        default: throw ProtocolError(code: .invalidRequest, message: "Only a regular file can be edited")
        }
        let stamp = FileReader.stamp(info)
        // One past the limit (plus a BOM) tells a file that grew since `fstat`.
        let limit = EditorLimits.maxBytes + bom.count + 1
        guard Int(info.st_size) < limit else { return .readOnly(.tooLarge, stamp: stamp) }
        var data = [UInt8](repeating: 0, count: limit)
        var total = 0
        while total < limit {
            let count = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + total, limit - total) }
            if count < 0 {
                if errno == EINTR { continue }
                throw error(errno: errno, path: path)
            }
            if count == 0 { break }
            total += count
        }
        data.removeSubrange(total...)
        let hasBOM = data.starts(with: bom)
        if hasBOM { data.removeFirst(bom.count) }
        guard data.count <= EditorLimits.maxBytes else { return .readOnly(.tooLarge, stamp: stamp) }
        guard !data.contains(0) else { return .readOnly(.binary, stamp: stamp) }
        guard let text = String(validating: data, as: UTF8.self) else { return .readOnly(.notUTF8, stamp: stamp) }
        let result = access(url.path(percentEncoded: false), W_OK)
        return .text(text, bom: hasBOM, stamp: stamp, writable: isWritable(accessResult: result, errno: errno))
    }

    /// Only a permission error makes a file unwritable: one deleted or replaced since it was read (`ENOENT`) is the next
    /// check's `deleted`, never "no permission".
    static func isWritable(accessResult: Int32, errno code: Int32) -> Bool {
        accessResult == 0 || ![EACCES, EPERM, EROFS].contains(code)
    }

    /// Why a write failed with `code`, as the strip says it ("Can't save: <reason>", #1204): lower case, no path.
    static func failureReason(_ code: Int32) -> String {
        switch code {
        case ENOSPC, EDQUOT: "the disk is full"
        case EIO: "the disk reported an error"
        case ENXIO, ENODEV, ESTALE: "the volume is gone"
        default: String(cString: strerror(code)).lowercased()
        }
    }

    /// Writes `text` (with the BOM when `bom`) over the file in place, only if it is still the regular file stamped
    /// `expected`; then truncates to the new length. Never creates the file. `finalStat` (tests) stamps the written file.
    static func write(
        _ url: URL, text: String, bom withBOM: Bool, expected: String?, finalStat: (Int32, inout stat) -> Int32 = { fstat($0, &$1) }
    ) -> Written {
        var descriptor: Int32
        repeat {
            descriptor = Darwin.open(url.path(percentEncoded: false), O_WRONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR, ELOOP, ENXIO, EISDIR: return .gone
            case EACCES, EPERM, EROFS: return .denied
            default: return .failed(errno, stamp: nil)
            }
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .failed(errno, stamp: nil) }
        guard info.st_mode & S_IFMT == S_IFREG else { return .gone }
        guard FileReader.stamp(info) == expected else { return .changed }
        var bytes = withBOM ? bom : []
        bytes.append(contentsOf: text.utf8)
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress! + written, bytes.count - written, off_t(written)) }
            if count < 0 {
                if errno == EINTR { continue }
                return failed(errno, descriptor)
            }
            written += count
        }
        guard ftruncate(descriptor, off_t(bytes.count)) == 0 else { return failed(errno, descriptor) }
        // The bytes are on disk: never `.failed` from here (#1225: the buffer would keep the old stamp and merge its own
        // write back as an outside change). No stamp = unknown: the next read re-stamps it and finds its own text.
        return .written(stamp: finalStat(descriptor, &info) == 0 ? FileReader.stamp(info) : nil)
    }

    /// `editor.saveCopy` (#1175): `text` (with the BOM when `bom`) as a new file at `url` (mode 0666 less the umask). An
    /// existing name is `fileExists` unless `replace`, which overwrites a regular file in place (never through a symlink:
    /// `O_NOFOLLOW_ANY`). Missing folder `notFound`; a folder, symlink or other non-regular file `invalidRequest`;
    /// unwritable `permissionDenied`. A new file a failed write left behind is removed (a retry must not read it as taken);
    /// a replaced one may be cut short. `path` (as the client sent it) is only for messages.
    static func writeCopy(_ url: URL, text: String, bom withBOM: Bool, replace: Bool, path: String) throws(ProtocolError) {
        var created = false
        do {
            try writeCopyBody(url, text: text, bom: withBOM, replace: replace, path: path, created: &created)
        } catch {
            // Only the file this call made (`O_EXCL`), never one that was there.
            if created { unlink(url.path(percentEncoded: false)) }
            throw error
        }
    }

    private static func writeCopyBody(
        _ url: URL, text: String, bom withBOM: Bool, replace: Bool, path: String, created: inout Bool
    ) throws(ProtocolError) {
        let flags = O_WRONLY | O_CREAT | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | (replace ? 0 : O_EXCL)
        var descriptor: Int32
        repeat {
            descriptor = Darwin.open(url.path(percentEncoded: false), flags, 0o666)
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else {
            switch errno {
            case EEXIST: throw ProtocolError(code: .fileExists, message: "\(path) already exists")
            case ENOENT, ENOTDIR: throw ProtocolError(code: .notFound, message: "No such folder for \(path)")
            case EISDIR: throw ProtocolError(code: .invalidRequest, message: "\(path) is a folder")
            case ELOOP: throw ProtocolError(code: .invalidRequest, message: "\(path) is a symlink; a copy never replaces one")
            case EACCES, EPERM, EROFS: throw ProtocolError(code: .permissionDenied, message: "Percolator can't write \(path).")
            case let code: throw ProtocolError(code: .internalError, message: "Couldn't write \(path): \(String(cString: strerror(code)))")
            }
        }
        created = !replace
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw writeError(errno, path: path) }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ProtocolError(code: .invalidRequest, message: "Only a regular file can be replaced")
        }
        var bytes = withBOM ? bom : []
        bytes.append(contentsOf: text.utf8)
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress! + written, bytes.count - written, off_t(written)) }
            if count < 0 {
                if errno == EINTR { continue }
                throw writeError(errno, path: path)
            }
            written += count
        }
        guard ftruncate(descriptor, off_t(bytes.count)) == 0 else { throw writeError(errno, path: path) }
    }

    private static func writeError(_ code: Int32, path: String) -> ProtocolError {
        ProtocolError(code: .internalError, message: "Couldn't write \(path): \(String(cString: strerror(code)))")
    }

    /// A write that failed after the open: the file's stamp as it is now (it may hold part of the new text).
    private static func failed(_ code: Int32, _ descriptor: Int32) -> Written {
        var info = stat()
        return .failed(code, stamp: fstat(descriptor, &info) == 0 ? FileReader.stamp(info) : nil)
    }

    /// The most common line ending in `text`; `\n` when none or tied.
    static func dominantLineEnding(_ text: String) -> EditorLineEnding {
        var lf = 0, crlf = 0, cr = 0
        var previousCR = false
        for unit in text.utf8 {
            if unit == 0x0A {
                if previousCR { crlf += 1; cr -= 1 } else { lf += 1 }
            } else if unit == 0x0D {
                cr += 1
            }
            previousCR = unit == 0x0D
        }
        if crlf > lf, crlf >= cr { return .crlf }
        if cr > lf, cr > crlf { return .cr }
        return .lf
    }

    private static func openFile(_ url: URL, flags: Int32, path: String) throws(ProtocolError) -> Int32 {
        var descriptor: Int32
        repeat {
            descriptor = Darwin.open(url.path(percentEncoded: false), flags | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        // ELOOP: a symlink in some component; never followed, reads as missing.
        guard descriptor >= 0 else { throw error(errno: errno == ELOOP ? ENOENT : errno, path: path) }
        return descriptor
    }

    private static func error(errno code: Int32, path: String) -> ProtocolError {
        switch code {
        case EACCES, EPERM: ProtocolError(code: .permissionDenied, message: "Percolator can't read \(path).")
        case ENOENT, ENOTDIR: ProtocolError(code: .notFound, message: "No such file: \(path)")
        default: ProtocolError(code: .internalError, message: "Couldn't read \(path): \(String(cString: strerror(code)))")
        }
    }
}
