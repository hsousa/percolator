import Darwin
import Foundation
import Synchronization

// Pure probes for the browser host's launch-time effects (#339): network destinations in a Chromium net log, the
// frontmost app (`lsappinfo`), unified log entries (`log show`), the host's Info.plist keys. Used by `RealBrowserHostLaunchTests` (opt-in);
// tested always by `LaunchEffectsTests`.

/// Where an IP literal points. Anything but `loopback` breaks the host's launch rule (spec #322: no LAN, multicast or
/// internet traffic at launch).
enum DestinationClass: String, Sendable {
    case loopback, linkLocal, multicast, privateLAN, other

    /// IPv4/IPv6 literal (no brackets, no port); nil for anything else (hostnames, partial forms).
    static func classify(_ address: String) -> DestinationClass? {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            return classify(v4: withUnsafeBytes(of: &v4) { Array($0) })
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return nil }
        let b = withUnsafeBytes(of: &v6) { Array($0) }
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF { return classify(v4: Array(b[12...])) }
        if b[0..<15].allSatisfy({ $0 == 0 }), b[15] == 1 { return .loopback }
        if b[0] == 0xFE, b[1] & 0xC0 == 0x80 { return .linkLocal }
        if b[0] == 0xFF { return .multicast }
        if b[0] & 0xFE == 0xFC { return .privateLAN }
        return .other
    }

    private static func classify(v4 b: [UInt8]) -> DestinationClass {
        switch (b[0], b[1]) {
        case (127, _): .loopback
        case (169, 254): .linkLocal
        case (224...239, _): .multicast
        case (10, _), (172, 16...31), (192, 168), (100, 64...127): .privateLAN
        default: .other
        }
    }
}

/// Destinations in a Chromium net log (`--log-net-log=<file> --net-log-capture-mode=Everything`).
enum NetLogScan {
    struct Unparseable: Error, CustomStringConvertible {
        var description: String
    }

    static let keys: Set<String> = ["address", "address_list", "host", "local_address", "peer_address", "remote_address",
                                    "source_address", "url"]
    static let networkSchemes: Set<String> = ["http", "https", "ws", "wss"]
    static let udpSources: Set<String> = ["UDP_SOCKET", "UDP_CLIENT_SOCKET"]
    static let connectEvents: Set<String> = ["UDP_CONNECT", "SOCKET_CONNECT"]
    /// Any of these on a linked source = it put (or tried to put) a datagram on the wire.
    static let sendEvents: Set<String> = ["UDP_BYTES_SENT", "UDP_SEND_ERROR"]
    static let localKeys: Set<String> = ["local_address", "source_address"]

    /// `violations`: every non-loopback destination, `"<class> <value> (event type <n> <NAME>)"` for IP literals,
    /// `"hostname <value>"` for names other than localhost; each once, in log order.
    /// `routeLookups`: exempted, reported apart. Only a public (`.other`) IP literal in a connect event (`UDP_CONNECT`,
    /// `SOCKET_CONNECT`) on a `UDP_SOCKET`/`UDP_CLIENT_SOCKET` source whose linked group (`source_dependency`, union)
    /// never logs `UDP_BYTES_SENT`/`UDP_SEND_ERROR`: a UDP `connect()` is a route lookup, no packet leaves (measured,
    /// CEF 156: HostResolver's IPv6 reachability probe connects to `[2001:4860:4860::8888]:443` at the first resolve,
    /// even of `127.0.0.1`). On such a silent probe socket the host's own address (`UDP_LOCAL_ADDRESS`,
    /// `local_address`/`source_address`; a ULA or link-local on a Mac with IPv6) is not a destination. Loopback-only
    /// rules otherwise: LAN, link-local, multicast and hostnames never qualify, mDNS/SSDP/DNS send datagrams.
    /// Chromium streams events and writes the closing `]}` only on a clean shutdown: an unterminated log (host killed)
    /// is repaired first. Other parse failures throw.
    static func scan(inNetLog json: Data) throws -> (violations: [String], routeLookups: [String]) {
        let root = try parse(json)
        guard let events = (root["events"] as? [Any])?.compactMap({ $0 as? [String: Any] }) else {
            throw Unparseable(description: "net log without an events array (keys \(root.keys.sorted()))")
        }
        let constants = root["constants"] as? [String: Any]
        let eventNames = inverted(constants?["logEventTypes"])
        let sourceNames = inverted(constants?["logSourceType"])
        var links = SourceLinks()
        var sending: Set<Int> = []
        for event in events {
            let source = event["source"] as? [String: Any]
            guard let id = source?["id"] as? Int else { continue }
            if let dependency = ((event["params"] as? [String: Any])?["source_dependency"] as? [String: Any])?["id"] as? Int {
                links.union(id, dependency)
            }
            if let type = event["type"] as? Int, let name = eventNames[type], sendEvents.contains(name) { sending.insert(id) }
        }
        let sendingGroups = Set(sending.map { links.root($0) })
        var violations: [String] = []
        var lookups: [String] = []
        for event in events {
            let type = event["type"] as? Int
            let eventName = type.flatMap { eventNames[$0] }
            let label = type.map { n in eventName.map { "\(n) \($0)" } ?? String(n) } ?? "?"
            let source = event["source"] as? [String: Any]
            let udp = (source?["type"] as? Int).flatMap { sourceNames[$0] }.map(udpSources.contains) == true
            let silent = udp && (source?["id"] as? Int).map { !sendingGroups.contains(links.root($0)) } == true
            walk(event["params"]) { key, value in
                guard let (kind, found) = destination(key: key, value: value, type: label) else { return }
                if silent, localKeys.contains(key) || eventName == "UDP_LOCAL_ADDRESS" { return }  // our own address
                if silent, kind == .other, eventName.map(connectEvents.contains) == true {
                    if !lookups.contains(found) { lookups.append(found) }
                } else if !violations.contains(found) {
                    violations.append(found)
                }
            }
        }
        return (violations, lookups.filter { lookup in !violations.contains(lookup) })
    }

    static func violations(inNetLog json: Data) throws -> [String] {
        try scan(inNetLog: json).violations
    }

    private static func inverted(_ map: Any?) -> [Int: String] {
        var result: [Int: String] = [:]
        for (name, value) in map as? [String: Any] ?? [:] {
            if let number = value as? Int { result[number] = name }
        }
        return result
    }

    /// Union-find over net log source ids.
    private struct SourceLinks {
        var parent: [Int: Int] = [:]

        func root(_ id: Int) -> Int {
            var current = id
            while let next = parent[current], next != current { current = next }
            return current
        }

        mutating func union(_ a: Int, _ b: Int) {
            let (ra, rb) = (root(a), root(b))
            if ra != rb { parent[ra] = rb }
        }
    }

    private static func parse(_ json: Data) throws -> [String: Any] {
        if let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] { return root }
        var text = String(decoding: json, as: UTF8.self)
        while let last = text.last, last.isWhitespace || last == "," { text.removeLast() }
        text += "]}"
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw Unparseable(description: "net log is not JSON, even with a closing ]} (\(json.count) bytes)")
        }
        return root
    }

    private static func walk(_ node: Any?, _ visit: (String, String) -> Void) {
        if let dictionary = node as? [String: Any] {
            for (key, value) in dictionary.sorted(by: { $0.key < $1.key }) {
                if keys.contains(key), let string = value as? String {
                    visit(key, string)
                } else if keys.contains(key), let strings = value as? [String] {
                    for string in strings { visit(key, string) }
                } else {
                    walk(value, visit)
                }
            }
        } else if let array = node as? [Any] {
            for element in array { walk(element, visit) }
        }
    }

    /// The destination's class (nil = hostname) and its report line; nil = loopback, localhost or not a destination.
    private static func destination(key: String, value: String, type: String) -> (DestinationClass?, String)? {
        guard let host = host(key: key, value: value) else { return nil }
        if let kind = DestinationClass.classify(host) {
            return kind == .loopback ? nil : (kind, "\(kind.rawValue) \(value) (event type \(type))")
        }
        return host.lowercased() == "localhost" ? nil : (nil, "hostname \(value)")
    }

    /// The host part of `value` (scheme, userinfo, port and brackets stripped); nil = not a network destination.
    private static func host(key: String, value: String) -> String? {
        var authority = Substring(value)
        if let range = value.range(of: "://") {
            guard networkSchemes.contains(value[..<range.lowerBound].lowercased()) else { return nil }
            authority = value[range.upperBound...].prefix { !"/?#".contains($0) }
        } else if key == "url" {
            return nil  // about:blank, data:, chrome:…: no destination
        }
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            return String(authority[authority.index(after: authority.startIndex)..<close])
        }
        if authority.filter({ $0 == ":" }).count == 1 { authority = authority.prefix { $0 != ":" } }
        return authority.isEmpty ? nil : String(authority)
    }
}

/// The frontmost app, from LaunchServices (`lsappinfo`).
enum FrontmostProbe {
    static func frontmostBundleID() -> String? {
        guard let asn = parseASN(run(["front"])) else { return nil }
        return parseBundleID(run(["info", "-only", "bundleid", asn]))
    }

    /// `lsappinfo front`: `ASN:0x0-0x12012:` (first line).
    static func parseASN(_ output: String) -> String? {
        let line = output.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.hasPrefix("ASN:") ? line : nil
    }

    /// `lsappinfo info -only bundleid <asn>`: `bundleID="…"` (macOS 27 prints the whole record) or the older
    /// `"CFBundleIdentifier"="…"`; nil for `[ NULL ]` or anything else.
    static func parseBundleID(_ info: String) -> String? {
        for marker in ["bundleID=\"", "\"CFBundleIdentifier\"=\""] {
            guard let start = info.range(of: marker) else { continue }
            let id = info[start.upperBound...].prefix { $0 != "\"" }
            if !id.isEmpty { return String(id) }
        }
        return nil
    }

    /// Samples `provider` every `every` until `done` (checked after each sample); every distinct id seen.
    static func poll(every: Duration, provider: @Sendable () -> String? = { frontmostBundleID() },
                     until done: () async -> Bool) async -> Set<String> {
        var seen: Set<String> = []
        while true {
            if let id = provider() { seen.insert(id) }
            if await done() { return seen }
            try? await Task.sleep(for: every)
        }
    }

    private static func run(_ arguments: [String]) -> String {
        (try? LaunchEffectsTool.run("/usr/bin/lsappinfo", arguments).output) ?? ""
    }
}

/// Unified log entries (`log show`; readable without privileges: measured, macOS 27).
enum UnifiedLog {
    struct Failed: Error, CustomStringConvertible {
        var description: String
    }

    /// `(process == P … OR processID == N …) AND (eventMessage CONTAINS[c] "g" OR …)`; the grep part only when non-empty.
    static func predicate(processes: [String], pids: [pid_t], grep: [String]) -> String {
        let sources = processes.map { #"process == "\#(quoted($0))""# } + pids.map { "processID == \($0)" }
        var predicate = "(" + sources.joined(separator: " OR ") + ")"
        if !grep.isEmpty {
            predicate += " AND (" + grep.map { #"eventMessage CONTAINS[c] "\#(quoted($0))""# }.joined(separator: " OR ") + ")"
        }
        return predicate
    }

    /// Entry lines of `log show --style compact` (header and blank lines dropped).
    static func lines(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.isEmpty && !$0.hasPrefix("Timestamp ") && !$0.hasPrefix("Filtering the log data") }
    }

    /// Entries (info + debug included) since `since` (1 s earlier: `--start` takes whole seconds) matching the predicate.
    static func entries(processes: [String], pids: [pid_t], since: Date, grep: [String]) throws -> [String] {
        precondition(!processes.isEmpty || !pids.isEmpty, "a log query needs a process or pids")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let start = formatter.string(from: since.addingTimeInterval(-1))
        let result = try LaunchEffectsTool.run("/usr/bin/log", ["show", "--start", start, "--info", "--debug", "--style", "compact",
                                                                "--predicate", predicate(processes: processes, pids: pids, grep: grep)])
        guard result.status == 0 else {
            throw Failed(description: "log show exited \(result.status): \(result.error.prefix(500))")
        }
        return lines(result.output)
    }

    /// `pid=N` in `line`, not followed by another digit (btm's attribution form).
    static func line(_ line: String, namesPID pid: pid_t) -> Bool {
        var rest = Substring(line)
        while let range = rest.range(of: "pid=\(pid)") {
            rest = rest[range.upperBound...]
            if rest.first?.isNumber != true { return true }
        }
        return false
    }

    private static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// Which daemon log lines (usernoted, btm) a host launch is answerable for (#339). usernoted names the host only by
/// bundle id and a code-sign clone path (`/var/folders/…/dev.percolator.browser-host.code_sign_clone/…`, no pid:
/// measured, macOS 27), so a bundle-id line can't be tied to a run by itself.
enum RunAttribution {
    struct Split: Equatable, Sendable {
        /// Lines that fail the check.
        var failing: [String] = []
        /// Bundle-id/app-name lines not tied to this run while another host was alive: printed, not failed.
        var unattributed: [String] = []
    }

    /// `lines` naming a run marker (temp dir, app path) or a run pid (`pid=N`) always fail; lines naming the host only by
    /// `names` fail too unless `foreignHosts` is non-empty (another worktree's host or an install could be the cause).
    static func split(_ lines: [String], markers: [String], pids: [pid_t], names: [String], foreignHosts: [pid_t]) -> Split {
        var split = Split()
        for line in lines {
            if markers.contains(where: line.contains) || pids.contains(where: { UnifiedLog.line(line, namesPID: $0) }) {
                split.failing.append(line)
            } else if names.contains(where: { line.localizedCaseInsensitiveContains($0) }) {
                if foreignHosts.isEmpty { split.failing.append(line) } else { split.unattributed.append(line) }
            }
        }
        return split
    }
}

/// The Info.plist keys that keep the host out of the Dock, app switcher and background-item notices (#339): the host
/// app `LSBackgroundOnly` true, every helper app (`Contents/Frameworks/*.app`) `LSUIElement` true.
enum LaunchPlist {
    /// nil = `key` is true in `plist`; else a failure naming the key and `bundle`.
    static func check(plist: URL, key: String, bundle: String) -> String? {
        guard let data = try? Data(contentsOf: plist),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return "\(bundle): no readable Info.plist at \(plist.path)"
        }
        guard let value = root[key] else { return "\(bundle): \(key) missing (must be true)" }
        return value as? Bool == true ? nil : "\(bundle): \(key) is \(value) (must be true)"
    }

    /// Every failure for the host app at `app`; also one when it has no helper app at all (nothing checked).
    static func violations(app: URL) -> [String] {
        var failures: [String] = []
        if let failure = check(plist: app.appending(path: "Contents/Info.plist"), key: "LSBackgroundOnly", bundle: app.lastPathComponent) {
            failures.append(failure)
        }
        let frameworks = app.appending(path: "Contents/Frameworks", directoryHint: .isDirectory)
        let helpers = ((try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []).filter { $0.hasSuffix(".app") }.sorted()
        if helpers.isEmpty { failures.append("\(app.lastPathComponent): no helper app under Contents/Frameworks") }
        for helper in helpers {
            let plist = frameworks.appending(path: "\(helper)/Contents/Info.plist")
            if let failure = check(plist: plist, key: "LSUIElement", bundle: helper) { failures.append(failure) }
        }
        return failures
    }
}

enum LaunchEffectsTool {
    /// Runs `tool` to completion; stdout, stderr (read concurrently: no pipe deadlock) and the exit status.
    /// `timeout`: SIGTERM after that long (status then 15), for tools that may wait on a person (an auth dialog).
    static func run(_ tool: String, _ arguments: [String], timeout: Duration? = nil) throws -> (output: String, error: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let deadline = timeout.map { limit in
            let item = DispatchWorkItem { [process] in if process.isRunning { process.terminate() } }
            let (seconds, attoseconds) = limit.components
            let nanoseconds = max(0, Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
            DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(nanoseconds), execute: item)
            return item
        }
        defer { deadline?.cancel() }
        let errorData = Mutex(Data())
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            let data = err.fileHandleForReading.readDataToEndOfFile()
            errorData.withLock { $0 = data }
        }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        group.wait()
        return (String(decoding: output, as: UTF8.self), String(decoding: errorData.withLock { $0 }, as: UTF8.self),
                process.terminationStatus)
    }
}

/// Background Task Management items (`sfltool dumpbtm`: no root, but it asks authd for an administrator right
/// (`AuthorizationCopyRights`), i.e. a password dialog unless a recent authorization is still cached: measured, macOS
/// 27; identifiers and paths shown, the home folder printed as `/Users/<uid>`).
enum BTMSnapshot {
    struct Item: Hashable, Sendable {
        /// `Records for UID <n>` section the item is listed under (nil before any header).
        var uid: String?
        var identifier: String
        var url: String?
        var parent: String?
        var executablePath: String?

        /// `<uid>/<identifier>`: one key per item (the same identifier can be listed under several UIDs).
        var key: String { "\(uid ?? "?")/\(identifier)" }
    }

    /// Every item key (`Item.key`) in the dump; empty for empty or unknown text.
    static func parse(sfltoolDump: String) -> Set<String> {
        Set(items(sfltoolDump: sfltoolDump).map(\.key))
    }

    /// Items in dump order. An item starts at a ` #N:` line alone (embedded-item lines `#N: <id>` carry a value) and
    /// counts once it has an `Identifier:`; other fields are optional.
    static func items(sfltoolDump: String) -> [Item] {
        var result: [Item] = []
        var uid: String?
        var current: Item?
        var fields: [String: String] = [:]
        func flush() {
            if var item = current, let identifier = fields["Identifier"], !identifier.isEmpty {
                item.identifier = identifier
                item.url = fields["URL"]
                item.parent = fields["Parent Identifier"]
                item.executablePath = fields["Executable Path"]
                result.append(item)
            }
            current = nil
            fields = [:]
        }
        for raw in sfltoolDump.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Records for UID ") {
                flush()
                uid = line.dropFirst("Records for UID ".count).split(separator: " ").first.map(String.init)
            } else if line.hasPrefix("#"), line.hasSuffix(":"), line.dropFirst().dropLast().allSatisfy(\.isNumber), line.count > 2 {
                flush()
                current = Item(uid: uid, identifier: "")
            } else if current != nil, let colon = line.range(of: ": ") {
                let key = String(line[..<colon.lowerBound])
                if fields[key] == nil { fields[key] = String(line[colon.upperBound...]) }
            }
        }
        flush()
        return result
    }

    /// Keys in `after` and not `before`, minus the items `label` explains: an item whose identifier, URL or executable
    /// path names `label`, and that item's parent (BTM files a legacy agent under a developer item).
    static func unexplained(before: Set<String>, after: [Item], excusing label: String) -> [String] {
        let own = after.filter { item in
            [item.identifier, item.url ?? "", item.executablePath ?? ""].contains { $0.contains(label) }
        }
        var excused = Set(own.map(\.key))
        for item in own {
            if let parent = item.parent { excused.insert("\(item.uid ?? "?")/\(parent)") }
        }
        return after.map(\.key).filter { !before.contains($0) && !excused.contains($0) }.reduce(into: []) { keys, key in
            if !keys.contains(key) { keys.append(key) }
        }
    }
}

/// Who a process belongs to: its parent chain (`ps`) and the kernel's responsible process.
enum ResponsibleProcess {
    struct Row: Equatable, Sendable {
        var ppid: pid_t
        var pid: pid_t
        var command: String
    }

    /// `ps -o ppid=,pid=,comm=` lines (`-p <pid>` or `-ax`); a line without two leading integers is skipped.
    static func parse(psOutput: String) -> [Row] {
        psOutput.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, let ppid = pid_t(parts[0]), let pid = pid_t(parts[1]) else { return nil }
            return Row(ppid: ppid, pid: pid, command: parts.count == 3 ? String(parts[2]) : "")
        }
    }

    /// Parent chain of `pid`, nearest first, ending at launchd (1) or the first pid not in `rows`; cycles stop.
    static func ancestors(of pid: pid_t, in rows: [Row]) -> [pid_t] {
        let parents = Dictionary(rows.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { first, _ in first })
        var chain: [pid_t] = []
        var current = pid
        while let parent = parents[current], parent > 0, !chain.contains(parent), parent != pid {
            chain.append(parent)
            if parent == 1 { break }
            current = parent
        }
        return chain
    }

    /// Every process now (`ps -axo ppid=,pid=,comm=`).
    static func snapshot() -> [Row] {
        parse(psOutput: (try? LaunchEffectsTool.run("/bin/ps", ["-axo", "ppid=,pid=,comm="]).output) ?? "")
    }

    /// The process the system holds responsible for `pid` (TCC prompts, BTM attribution): libsystem's
    /// `responsibility_get_pid_responsible_for_pid` (SPI, no root; `launchctl procinfo` needs root: measured, macOS 27).
    /// nil = the symbol is missing or the call failed: the caller must report the check as not done.
    static func responsiblePID(of pid: pid_t) -> pid_t? {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        let responsible = unsafeBitCast(symbol, to: Responsible.self)(pid)
        return responsible > 0 ? responsible : nil
    }
}

/// A throwaway LaunchAgent in the logged-in user's gui domain (#339): `~/Library/LaunchAgents/<label>.plist`, label
/// `dev.percolator.test.launchagent.<uuid8>` (never another label: `init` refuses it), `RunAtLoad`, no `KeepAlive`
/// (never respawned), `PERCOLATOR_HOME` = the given temp home. `bootout()` is idempotent and removes the plist.
final class LaunchAgentFixture: Sendable {
    struct Failed: Error, CustomStringConvertible {
        var description: String
    }

    /// `launchctl print` fields at the job's top level (nested dicts such as coalitions skipped).
    struct Job: Equatable, Sendable {
        var pid: pid_t?
        var state: String?
    }

    static let labelPrefix = "dev.percolator.test.launchagent."

    let label: String
    let daemon: URL
    let home: URL
    let arguments: [String]
    let plist: URL
    let stderrLog: URL
    let domain: String
    /// `launchctl` binary; a test seam (an always-on teardown test scripts it), `/bin/launchctl` otherwise.
    let launchctl: String

    static func uniqueLabel() -> String {
        labelPrefix + UUID().uuidString.lowercased().prefix(8)
    }

    /// Writes the plist (nothing loaded yet). `arguments` follow the program in `ProgramArguments`; stderr goes to
    /// `<home's parent>/agent-stderr.log`.
    init(label: String, daemon: URL, home: URL, arguments: [String] = [],
         agentsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents",
                                                                                           directoryHint: .isDirectory),
         launchctl: String = "/bin/launchctl") throws {
        let suffix = label.dropFirst(Self.labelPrefix.count)
        guard label.hasPrefix(Self.labelPrefix), suffix.count == 8, suffix.allSatisfy(\.isHexDigit) else {
            throw Failed(description: "refusing label \(label): only \(Self.labelPrefix)<uuid8>")
        }
        self.label = label
        self.daemon = daemon
        self.home = home
        self.arguments = arguments
        self.launchctl = launchctl
        plist = agentsDirectory.appending(path: "\(label).plist")
        stderrLog = home.deletingLastPathComponent().appending(path: "agent-stderr.log")
        domain = "gui/\(getuid())"
        let contents: [String: Any] = [
            "Label": label,
            "ProgramArguments": [daemon.path] + arguments,
            "EnvironmentVariables": ["PERCOLATOR_HOME": home.path],
            "RunAtLoad": true,
            "StandardErrorPath": stderrLog.path,
            "StandardOutPath": "/dev/null",
        ]
        try FileManager.default.createDirectory(at: agentsDirectory, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
        try data.write(to: plist, options: .withoutOverwriting)
    }

    var target: String { "\(domain)/\(label)" }

    /// `launchctl bootstrap gui/<uid> <plist>`.
    func bootstrap() throws {
        let result = try LaunchEffectsTool.run(launchctl, ["bootstrap", domain, plist.path])
        guard result.status == 0 else {
            throw Failed(description: "launchctl bootstrap \(domain) \(plist.path) exited \(result.status): \(result.error)")
        }
    }

    /// `launchctl bootout gui/<uid>/<label>` when loaded, then the plist removed. Safe to repeat; throws only when the
    /// job is still loaded afterwards. Returns whether a loaded job was booted out.
    @discardableResult
    func bootout() throws -> Bool {
        let wasLoaded = isLoaded
        var failure: String?
        if wasLoaded {
            let result = try LaunchEffectsTool.run(launchctl, ["bootout", target])
            if result.status != 0, isLoaded { failure = "launchctl bootout \(target) exited \(result.status): \(result.error)" }
        }
        try? FileManager.default.removeItem(at: plist)
        if let failure { throw Failed(description: failure) }
        return wasLoaded
    }

    /// `launchctl print gui/<uid>/<label>` (status non-zero = not loaded).
    func printInfo() -> (output: String, status: Int32) {
        guard let result = try? LaunchEffectsTool.run(launchctl, ["print", target]) else { return ("", -1) }
        return (result.output, result.status)
    }

    var isLoaded: Bool { printInfo().status == 0 }

    var job: Job? {
        let info = printInfo()
        return info.status == 0 ? Self.job(fromPrint: info.output) : nil
    }

    /// Top-level `pid = N` / `state = s` of a `launchctl print` service dump; nil fields when absent (not running) or
    /// for unknown text.
    static func job(fromPrint output: String) -> Job {
        var job = Job()
        var depth = 0
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "}" {
                depth -= 1
                continue
            }
            if depth == 1 {
                if job.pid == nil, line.hasPrefix("pid = ") { job.pid = pid_t(line.dropFirst("pid = ".count)) }
                if job.state == nil, line.hasPrefix("state = ") { job.state = String(line.dropFirst("state = ".count)) }
            }
            if line.hasSuffix("{") { depth += 1 }
        }
        return job
    }

    /// Whether `launchctl list` output (`PID\tStatus\tLabel` rows) has a row for `label` exactly.
    static func listed(_ label: String, inList output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0.split(separator: "\t").last.map(String.init) == label }
    }

    /// Every `dev.percolator.test.*` label `launchctl list` shows (leftovers of any run of these tests).
    static func testLabels() -> [String] {
        let output = (try? LaunchEffectsTool.run("/bin/launchctl", ["list"]).output) ?? ""
        return output.split(whereSeparator: \.isNewline).compactMap { $0.split(separator: "\t").last.map(String.init) }
            .filter { $0.hasPrefix("dev.percolator.test.") }
    }
}

/// Signature errors in the unified log of a host launch (#339). `-67030` from the host is known-benign: Chromium's
/// `process_requirement.cc` evaluates a code requirement at startup and securityd logs
/// `[com.apple.securityd:security_exception] MacOS error: -67030` once per run, with no functional effect (CEF spike
/// 3697b30, results.md row 10: "in every run (harmless; retest under a real LaunchAgent)"; measured again 2026-11-07,
/// macOS 27, CEF 156: one line per launch, direct or under a LaunchAgent). Anything else is a failure: -67030 from the
/// daemon (its own signature), from a process that isn't this run's host or helpers, more host lines than
/// `benignHostBound`, or any other signature error.
enum SignatureLog {
    static let benignCode = "-67030"
    /// One per launch is what every run shows; 5 leaves room for a relaunch or a helper doing the same check while still
    /// catching a check that repeats per tab or request.
    static let benignHostBound = 5

    struct Verdict: Equatable, Sendable {
        var failures: [String] = []
        /// The tolerated host lines (printed by the caller so a CEF bump that changes them is visible).
        var benign: [String] = []
    }

    /// The pid of a `log show --style compact` line (`Process Name[PID:TID]`); nil when the form doesn't match.
    static func pid(ofLine line: String) -> pid_t? {
        guard let open = line.firstIndex(of: "[") else { return nil }
        let digits = line[line.index(after: open)...].prefix { $0.isNumber }
        guard !digits.isEmpty, digits.endIndex < line.endIndex, line[digits.endIndex] == ":" else { return nil }
        return pid_t(digits)
    }

    /// `lines`: signature-error entries of the launch window. `hostPIDs`: this run's host executable and helpers.
    static func classify(lines: [String], daemonPID: pid_t, hostPIDs: Set<pid_t>, bound: Int = benignHostBound) -> Verdict {
        var verdict = Verdict()
        for line in lines {
            let pid = pid(ofLine: line)
            if !line.contains(benignCode) {
                verdict.failures.append("signature error: \(line)")
            } else if pid == daemonPID {
                verdict.failures.append("-67030 from percolatord \(daemonPID) (the daemon's own signature): \(line)")
            } else if let pid, hostPIDs.contains(pid) {
                verdict.benign.append(line)
            } else {
                verdict.failures.append("-67030 from \(pid.map(String.init) ?? "an unknown pid"), not this run's host or helpers: \(line)")
            }
        }
        if verdict.benign.count > bound {
            verdict.failures.append("""
                \(verdict.benign.count) host -67030 lines, bound \(bound) (known-benign: one per launch; more means the check \
                repeats per tab/request or the host relaunched repeatedly)
                """)
        }
        return verdict
    }
}
