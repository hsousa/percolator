import Foundation
import PercolatorProtocol

/// `diff.blob`'s two reads (#1153): a file at the diff's base (git's object, never the work tree) and in the workspace now.
/// Each answers the side's size and, when `limit` is given and the side fits it, its bytes.
extension DiffComputer {
    /// `path` at `base`: `cat-file -s`, then (only within `limit`) `cat-file blob`: an object over it is never streamed.
    func baseBlob(_ path: String, at base: DiffBase, workspace: URL, limit: Int64?) async throws -> (size: Int64, data: Data?) {
        // `<rev>:<path>` names the blob; the path never reaches an option or pathspec.
        let object = "\(base.revision):\(path)"
        let text = try await read(["cat-file", "-s", object], in: workspace).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let size = Int64(text) else { throw ProtocolError(code: .gitFailed, message: "git gave no size for \(path)") }
        guard let limit, size <= limit else { return (size, nil) }
        // Capped at the size just read: an object never changes, so more would be git misbehaving.
        let (data, _) = try await git.data(Self.readOnly + ["cat-file", "blob", object], in: workspace, limit: Int(size))
        return (Int64(data.count), data)
    }

    /// The workspace file at `url` (already confined): opened `O_NOFOLLOW_ANY` (a symlink in any component, swapped in or
    /// not, reads as missing) and `O_NONBLOCK` (a FIFO never blocks); anything but a regular file is `notFound`.
    static func currentBlob(at url: URL, path: String, limit: Int64?) throws -> (size: Int64, data: Data?) {
        var descriptor: Int32
        repeat {
            descriptor = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else { throw blobError(errno: errno, path: path) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw blobError(errno: errno, path: path) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw blobError(errno: ENOENT, path: path) }
        let size = Int64(info.st_size)
        guard let limit, size <= limit else { return (size, nil) }
        // At most the `fstat` size: a file growing meanwhile is cut there (never past `limit`); one shrinking reads short.
        let capacity = Int(min(size, limit))
        var data = Data(count: capacity)
        var total = 0
        while total < capacity {
            let count = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + total, capacity - total) }
            if count < 0 {
                if errno == EINTR { continue }
                throw blobError(errno: errno, path: path)
            }
            if count == 0 { break }
            total += count
        }
        data.count = total
        return (Int64(total), data)
    }

    private static func blobError(errno code: Int32, path: String) -> ProtocolError {
        switch code {
        case ENOENT, ENOTDIR, ELOOP: ProtocolError(code: .notFound, message: "No such file: \(path)")
        case EACCES, EPERM: ProtocolError(code: .permissionDenied, message: "Percolator can't read \(path).")
        default: ProtocolError(code: .internalError, message: "Couldn't read \(path): \(String(cString: strerror(code)))")
        }
    }
}
