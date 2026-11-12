import Darwin
import Foundation
import PercolatorProtocol

/// The daemon's local Unix socket (#500), accepted with POSIX calls so each connection's peer pid is read at accept
/// (`NWListener` hides the descriptor). Mode 0600 before it listens. Descriptors are CLOEXEC from birth (`SpawnGate`)
/// and never raise SIGPIPE.
final class LocalSocketListener: Sendable {
    private let source: any DispatchSourceRead

    /// Binds and listens on `path` (a stale file there is the caller's to remove) and hands each accepted socket, with its
    /// peer, to `accepted` on `queue`. Throws `POSIXError` (or `socketPathTooLong`) and leaves nothing behind.
    init(path: String, queue: DispatchQueue, accepted: @escaping @Sendable (Int32, PeerProcess?) -> Void) throws {
        let bytes = Array(path.utf8)
        guard bytes.count <= PercolatorHome.maxSocketPathBytes else {
            throw FramedConnectionError.socketPathTooLong(path: path, bytes: bytes.count, limit: PercolatorHome.maxSocketPathBytes)
        }
        let fd: Int32 = SpawnGate.withLock {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            return fd
        }
        guard fd >= 0 else { throw Self.lastError() }
        do {
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.prefix($0.count - 1)) }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0 else { throw Self.lastError() }
            // Nobody can connect before `listen`, so the default mode is never reachable.
            guard chmod(path, 0o600) == 0, listen(fd, SOMAXCONN) == 0 else {
                let error = Self.lastError()
                unlink(path)
                throw error
            }
        } catch {
            close(fd)
            throw error
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // The handler holds the source until it is cancelled (Dispatch then drops its handlers).
        source.setEventHandler {
            while true {
                switch Self.accept(fd) {
                case .accepted(let client): accepted(client, PeerProcess.of(socket: client))
                case .drained: return
                case .outOfDescriptors:
                    // The connection stays pending and the source would fire again at once: pause instead of spinning (a
                    // cancel meanwhile completes at the resume).
                    source.suspend()
                    queue.asyncAfter(deadline: .now() + Self.descriptorRetry) { source.resume() }
                    return
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.activate()
        self.source = source
    }

    /// How long accepting pauses while the process is out of descriptors.
    static let descriptorRetry: DispatchTimeInterval = .milliseconds(100)

    /// Stops accepting and closes the listening socket (the socket file stays: the caller removes it).
    func cancel() {
        source.cancel()
    }

    private enum Accepted {
        case accepted(Int32)
        case drained
        case outOfDescriptors
    }

    /// One pending connection (CLOEXEC, no SIGPIPE), `drained` when none is left.
    private static func accept(_ fd: Int32) -> Accepted {
        while true {
            let (client, error): (Int32, Int32) = SpawnGate.withLock {
                let client = Darwin.accept(fd, nil, nil)
                let error = errno
                if client >= 0 { _ = fcntl(client, F_SETFD, FD_CLOEXEC) }
                return (client, error)
            }
            if client >= 0 {
                var on: Int32 = 1
                _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                return .accepted(client)
            }
            switch error {
            // A connection the peer abandoned before we took it: try the next one.
            case EINTR, ECONNABORTED: continue
            case EMFILE, ENFILE: return .outOfDescriptors
            default: return .drained
            }
        }
    }

    private static func lastError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
