import Darwin
import Synchronization

/// A plain BSD-socket TCP listener, as Node/libuv, Python, Go, Bun or nginx open one (Network.framework's own rules
/// don't apply to it): `socket`, options, `bind`, `listen`. Holds the port until `close()`.
final class BSDListener: Sendable {
    /// Where it binds: `127.0.0.1`, `::1`, `0.0.0.0`, `[::]` dual-stack (`IPV6_V6ONLY` 0, Node without a host) or
    /// `[::]` v6 only (`IPV6_V6ONLY` 1).
    enum Address: CustomStringConvertible, CaseIterable, Sendable {
        case loopback4, loopback6, any4, anyDualStack, any6Only

        var description: String {
            switch self {
            case .loopback4: "127.0.0.1"
            case .loopback6: "::1"
            case .any4: "0.0.0.0"
            case .anyDualStack: "[::] dual-stack"
            case .any6Only: "[::] v6-only"
            }
        }
    }

    /// Socket options set before `bind`. `reuseAddressAndPort` stands in for a second Percolator process (its
    /// `NWListener`s allow local endpoint reuse).
    enum Reuse: CustomStringConvertible, CaseIterable, Sendable {
        case none, reuseAddress, reuseAddressAndPort

        var description: String {
            switch self {
            case .none: "no options"
            case .reuseAddress: "SO_REUSEADDR"
            case .reuseAddressAndPort: "SO_REUSEADDR|SO_REUSEPORT"
            }
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let step: String
        let code: Int32
        var description: String { "\(step): \(String(cString: strerror(code))) (\(code))" }
    }

    /// -1 once closed.
    private let fd: Mutex<Int32>

    /// Binds and listens on `port` at `address`; throws `Failure` (errno of the failing step) when it cannot.
    init(port: UInt16, address: Address, reuse: Reuse = .none) throws {
        let isV6 = address != .loopback4 && address != .any4
        let fd = socket(isV6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure(step: "socket", code: errno) }
        do {
            if reuse != .none { try Self.set(fd, SOL_SOCKET, SO_REUSEADDR, 1) }
            if reuse == .reuseAddressAndPort { try Self.set(fd, SOL_SOCKET, SO_REUSEPORT, 1) }
            switch address {
            case .anyDualStack: try Self.set(fd, IPPROTO_IPV6, IPV6_V6ONLY, 0)
            case .any6Only: try Self.set(fd, IPPROTO_IPV6, IPV6_V6ONLY, 1)
            default: break
            }
            try Self.bind(fd, port: port, address: address)
            guard listen(fd, 16) == 0 else { throw Failure(step: "listen", code: errno) }
        } catch {
            Darwin.close(fd)
            throw error
        }
        self.fd = Mutex(fd)
    }

    deinit { close() }

    /// The errno `bind` (or an earlier step) fails with at `address:port`, nil when it binds (released at once).
    static func bindError(port: UInt16, address: Address, reuse: Reuse) -> Int32? {
        do {
            try BSDListener(port: port, address: address, reuse: reuse).close()
            return nil
        } catch let failure as Failure {
            return failure.code
        } catch {
            return -1
        }
    }

    private static func set(_ fd: Int32, _ level: Int32, _ name: Int32, _ value: Int32) throws {
        var value = value
        guard setsockopt(fd, level, name, &value, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw Failure(step: "setsockopt \(name)", code: errno)
        }
    }

    private static func bind(_ fd: Int32, port: UInt16, address: Address) throws {
        let result: Int32
        switch address {
        case .loopback4, .any4:
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = (address == .loopback4 ? INADDR_LOOPBACK : INADDR_ANY).bigEndian
            result = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        case .loopback6, .anyDualStack, .any6Only:
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            addr.sin6_addr = address == .loopback6 ? in6addr_loopback : in6addr_any
            result = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
        guard result == 0 else { throw Failure(step: "bind", code: errno) }
    }

    /// Frees the port (idempotent).
    func close() {
        let open = fd.withLock { fd -> Int32 in
            defer { fd = -1 }
            return fd
        }
        if open >= 0 { Darwin.close(open) }
    }
}
