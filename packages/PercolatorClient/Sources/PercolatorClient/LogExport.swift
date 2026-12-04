import Foundation
import OSLog

/// "Export Logs…" (#1258): this process's own `dev.percolator.*` entries (`OSLogStore`, current process only) under a
/// header naming the app, its protocol and each host's state at export time. Text only; the caller writes and shares it.
public enum LogExport {
    /// What the report opens with.
    public struct Header: Sendable {
        /// One host as it stood at export time (`hosts(of:)`).
        public struct Host: Sendable {
            public var name: String
            public var ref: String
            public var state: String
            public var peerProtocol: Int?
            public var daemonVersion: String?

            public init(name: String, ref: String, state: String, peerProtocol: Int?, daemonVersion: String?) {
                self.name = name
                self.ref = ref
                self.state = state
                self.peerProtocol = peerProtocol
                self.daemonVersion = daemonVersion
            }
        }

        public var app: String
        public var flavor: String
        public var protocolVersion: Int
        public var protocolWindow: String
        public var exportedAt: Date
        public var hosts: [Host]

        public init(app: String, flavor: String, protocolVersion: Int, protocolWindow: String, exportedAt: Date, hosts: [Host]) {
            self.app = app
            self.flavor = flavor
            self.protocolVersion = protocolVersion
            self.protocolWindow = protocolWindow
            self.exportedAt = exportedAt
            self.hosts = hosts
        }
    }

    /// One log entry.
    public struct Line: Sendable, Equatable {
        public var date: Date
        public var level: String
        public var subsystem: String
        public var category: String
        public var message: String
    }

    /// The report: the header, a blank line, then one line per entry (oldest first; a message's later lines indented).
    public static func render(header: Header, lines: [Line], timeZone: TimeZone = .current) -> String {
        let stamp = formatter("yyyy-MM-dd HH:mm:ss.SSS", timeZone)
        var text = "\(header.app), flavor \(header.flavor)\n"
        text += "Protocol \(header.protocolVersion) (window \(header.protocolWindow))\n"
        text += "Exported \(formatter("yyyy-MM-dd HH:mm:ss.SSS Z", timeZone).string(from: header.exportedAt))\n"
        if header.hosts.isEmpty {
            text += "Hosts: none\n"
        } else {
            text += "Hosts:\n"
            for host in header.hosts {
                var facts = [host.state]
                if let peer = host.peerProtocol { facts.append("protocol \(peer)") }
                if let daemon = host.daemonVersion { facts.append("daemon \(daemon)") }
                text += "  \(host.name) [\(host.ref)]: \(facts.joined(separator: ", "))\n"
            }
        }
        text += "\n"
        guard !lines.isEmpty else { return text + "(no entries)\n" }
        for line in lines {
            let message = line.message.replacingOccurrences(of: "\n", with: "\n    ")
            text += "\(stamp.string(from: line.date)) \(line.level) \(line.subsystem)/\(line.category): \(message)\n"
        }
        return text
    }

    /// Percolator's own subsystems (`dev.percolator.*`) only.
    public static func keeps(subsystem: String) -> Bool { subsystem.hasPrefix(subsystemPrefix) }

    public static func fileName(at date: Date, timeZone: TimeZone = .current) -> String {
        "Percolator-Logs-\(formatter("yyyy-MM-dd-HHmmss", timeZone).string(from: date)).txt"
    }

    /// This process's persisted `dev.percolator.*` entries since `since`, oldest first. Off the main actor: reading the
    /// store takes a while.
    @concurrent public static func collect(since: Date) async throws -> [Line] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem BEGINSWITH %@", subsystemPrefix)
        var lines: [Line] = []
        for entry in try store.getEntries(at: store.position(date: since), matching: predicate) {
            try Task.checkCancellation()
            guard let log = entry as? OSLogEntryLog, keeps(subsystem: log.subsystem), log.date >= since else { continue }
            lines.append(Line(date: log.date, level: name(of: log.level), subsystem: log.subsystem, category: log.category, message: log.composedMessage))
        }
        return lines
    }

    /// Every host's state right now, for the header.
    @MainActor public static func hosts(of hosts: HostsStore) -> [Header.Host] {
        hosts.hosts.map { host in
            var daemon: String?
            if case .connected(let version) = host.store.connection { daemon = version }
            return Header.Host(
                name: host.name, ref: host.ref.rawValue, state: state(status: host.status, link: host.store.connection),
                peerProtocol: host.store.peerProtocol, daemonVersion: daemon
            )
        }
    }

    /// The status and link by case name only: their payloads hold host keys, pairing codes and error text.
    static func state(status: RemoteHostStatus, link: DaemonStore.Connection) -> String {
        let name = String(describing: status).prefix { $0 != "(" }
        let linkName = switch link {
        case .connecting: "connecting"
        case .connected: "connected"
        case .reconnecting(let attempt): "reconnecting (attempt \(attempt))"
        case .versionMismatch: "versionMismatch"
        case .blocked: "blocked"
        case .stopped: "stopped"
        }
        return "\(name), link \(linkName)"
    }

    private static let subsystemPrefix = "dev.percolator."

    private static func name(of level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        case .undefined: "default"
        @unknown default: "default"
        }
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}
