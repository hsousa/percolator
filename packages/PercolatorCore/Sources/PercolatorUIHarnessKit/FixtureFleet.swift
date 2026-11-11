import Darwin
import Foundation

/// What the harness's HTTP routes drive (a fake in tests).
public protocol FixtureProvider: Sendable {
    func start(_ spec: FixtureSpec) async throws -> FixtureInfo
    /// False when no running fixture has that id.
    func stop(_ id: String) async -> Bool
}

/// Every fixture daemon one harness runs, by id. A start that fails leaves nothing behind (process and home); `stopAll`
/// (harness exit) stops whatever tests left running.
public actor FixtureFleet: FixtureProvider {
    /// Port races (another run took the free port before the daemon bound it) are retried with a new port.
    static let bindAttempts = 3

    private let binary: URL
    private let homeRoot: URL
    private let startupTimeout: Duration
    private let freePort: @Sendable () -> UInt16
    private var daemons: [String: FixtureDaemon] = [:]

    public init(
        binary: URL, homeRoot: URL = URL(fileURLWithPath: "/tmp", isDirectory: true), startupTimeout: Duration = .seconds(30),
        freePort: @escaping @Sendable () -> UInt16 = FixtureFleet.freeLoopbackPort
    ) {
        self.binary = binary
        self.homeRoot = homeRoot
        self.startupTimeout = startupTimeout
        self.freePort = freePort
    }

    public var ids: [String] { daemons.keys.sorted() }

    func daemon(_ id: String) -> FixtureDaemon? { daemons[id] }

    public func start(_ spec: FixtureSpec) async throws -> FixtureInfo {
        var attempt = 1
        while true {
            let daemon = try FixtureDaemon(binary: binary, homeRoot: homeRoot, remotePort: freePort())
            do {
                try await daemon.start(timeout: startupTimeout)
                let info = try await daemon.seed(spec)
                daemons[info.id] = daemon
                return info
            } catch FixtureError.listenerFailed where attempt < Self.bindAttempts {
                await daemon.stop()
                attempt += 1
            } catch {
                await daemon.stop()
                throw error
            }
        }
    }

    public func stop(_ id: String) async -> Bool {
        guard let daemon = daemons.removeValue(forKey: id) else { return false }
        await daemon.stop()
        return true
    }

    public func stopAll() async {
        let all = daemons.values
        daemons = [:]
        for daemon in all { await daemon.stop() }
    }

    /// A loopback port nothing listens on right now (bound to port 0, read back, closed).
    @Sendable public static func freeLoopbackPort() -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        precondition(descriptor >= 0, "socket() failed")
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(descriptor, address, length) == 0 && getsockname(descriptor, address, &length) == 0
            }
        }
        precondition(bound, "bind() to a loopback port failed")
        return UInt16(bigEndian: address.sin_port)
    }
}
