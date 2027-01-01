#if os(macOS)
import Darwin
import Foundation
import PercolatorProtocol

/// The app's socket for the helpers (#1709, ADR 0076), mode 0600 in Percolator's own folder. Hands on only connections `allows`
/// accepts; the others are closed unanswered.
public final class IssueLinkListener: Sendable {
    private let source: any DispatchSourceRead
    private let path: String
    /// The socket file as bound: another copy of the app may have put its own there since.
    private let inode: ino_t?

    /// `helper`: the one program that may connect.
    public convenience init(socket: URL, helper: URL, accepted: @escaping @Sendable (any FrameTransport) -> Void) throws {
        try self.init(socket: socket, allows: { CodeSignature.peer(of: $0, isProgramAt: helper) }, accepted: accepted)
    }

    init(socket url: URL, allows: @escaping @Sendable (Int32) -> Bool, accepted: @escaping @Sendable (any FrameTransport) -> Void) throws {
        let path = url.path, bytes = Array(path.utf8)
        guard bytes.count <= PercolatorHome.maxSocketPathBytes else {
            throw FramedConnectionError.socketPathTooLong(path: path, bytes: bytes.count, limit: PercolatorHome.maxSocketPathBytes)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Self.lastError() }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.prefix($0.count - 1)) }
        // One left by a crash, or an older copy of the app: the newest answers.
        unlink(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // Nobody can connect before `listen`, so the default mode is never reachable.
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            let error = Self.lastError()
            close(fd)
            throw error
        }
        self.path = path
        inode = Self.inode(of: path)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "percolator.issue-link"))
        source.setEventHandler {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                _ = fcntl(client, F_SETFD, FD_CLOEXEC)
                var on: Int32 = 1
                _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                if allows(client) { accepted(SocketTransport(fd: client)) } else { close(client) }
            }
        }
        source.setCancelHandler { close(fd) }
        source.activate()
    }

    public func cancel() {
        if let inode, Self.inode(of: path) == inode { unlink(path) }
        source.cancel()
    }

    deinit { source.cancel() }

    private static func inode(of path: String) -> ino_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : nil
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
#endif
