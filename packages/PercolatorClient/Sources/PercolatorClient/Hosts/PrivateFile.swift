import Foundation

/// Writes a file that is 0600 from the moment it exists: the bytes go to a temp file opened 0600 (`O_EXCL`) in the
/// same directory, which is then renamed over the destination. (The client can't use Core's copy of this.)
enum PrivateFile {
    static func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let temp = directory.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        var closed = false
        defer { if !closed { close(fd) } }
        do {
            // The umask can only narrow the mode `open` used; force exactly 0600 before any byte is written.
            guard fchmod(fd, 0o600) == 0 else { throw Self.posixError() }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = Foundation.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw Self.posixError()
                    }
                    offset += written
                }
            }
            guard fsync(fd) == 0 else { throw Self.posixError() }
            closed = true
            guard close(fd) == 0 else { throw Self.posixError() }
            guard rename(temp.path, url.path) == 0 else { throw Self.posixError() }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// A read failed because the file doesn't exist (and only that: any other failure is a real problem).
    static func isMissing(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoSuchFileError { return true }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT)
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM)
    }
}
