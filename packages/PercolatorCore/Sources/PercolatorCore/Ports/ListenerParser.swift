import Foundation

/// A process listening on a local TCP port.
struct Listener: Hashable, Sendable {
    var pid: Int32
    var command: String
    var port: Int
}

/// Parses `lsof -F pcn` output (`p<pid>`, `c<command>`, `n<address>:<port>` lines).
enum ListenerParser {
    /// Hosts reachable as `localhost`: loopback and wildcard binds. Anything else is not a dev server for this Mac.
    private static let localHosts: Set<String> = ["*", "127.0.0.1", "[::1]", "[::]", "localhost"]

    /// Listeners in first-seen order, deduped by pid + port; malformed lines and non-local addresses are ignored.
    static func parse(_ lsofFieldOutput: String) -> [Listener] {
        var result: [Listener] = []
        var seen = Set<Listener.Key>()
        var pid: Int32?
        var command = ""
        for line in lsofFieldOutput.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let value = line.dropFirst()
            switch tag {
            case "p":
                pid = Int32(value)
                command = ""
            case "c":
                command = String(value)
            case "n":
                guard let pid, let port = localPort(String(value)) else { continue }
                if seen.insert(Listener.Key(pid: pid, port: port)).inserted {
                    result.append(Listener(pid: pid, command: command, port: port))
                }
            default:
                continue
            }
        }
        return result
    }

    private static func localPort(_ name: String) -> Int? {
        guard let colon = name.lastIndex(of: ":") else { return nil }
        guard localHosts.contains(String(name[..<colon])) else { return nil }
        guard let port = Int(name[name.index(after: colon)...]), (1...65535).contains(port) else { return nil }
        return port
    }
}

extension Listener {
    fileprivate struct Key: Hashable {
        var pid: Int32
        var port: Int
    }
}
