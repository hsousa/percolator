import Foundation
import OSLog
import PercolatorProtocol

public enum HostRegistryError: Error, Equatable {
    case invalidURL
    case invalidName
    case duplicateURL
    case unknownHost
    case invalidKey
    case alreadyPinned
    /// An empty or non-token header name, or a value with a control character (CR/LF would split the request).
    case invalidHeader
    /// The host says it has header secrets but the secret store has none.
    case missingSecret
    /// The file on disk is from a newer version or couldn't be read: it is left alone, so nothing can be saved.
    case readOnly
}

/// What went wrong loading the file; the registry still works (empty) unless it's `newerVersion` or `unreadable`.
public enum HostRegistryLoadProblem: Equatable, Sendable {
    case newerVersion(Int)
    /// The file exists but couldn't be read (permissions, I/O): left alone, the registry is read-only.
    case unreadable
    /// Not a registry; moved aside as `hosts.json.corrupt-<uuid>`.
    case corrupt
}

/// The remote hosts this client knows (`hosts.json`, 0600, versioned). Header secrets live in the `SecretStore`
/// under `headers.<hostID>`, never in the file.
@MainActor
public final class HostRegistry {
    private nonisolated static let schemaVersion = 1

    /// The ids of the hosts `file` lists, read without loading a registry (the notification extension, #1129): a
    /// missing, unreadable or newer file lists none. Entries the registry would drop may be listed: only keys found
    /// for them are used.
    public nonisolated static func storedIDs(file: URL) -> [String] {
        guard let data = try? Data(contentsOf: file),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = root["version"] as? Int, version <= schemaVersion,
              let entries = root["hosts"] as? [Any] else { return [] }
        return entries.compactMap { ($0 as? [String: Any])?["id"] as? String }
    }
    /// Routes kept per host.
    public static let maxRoutes = 8
    /// How many of a welcome's routes are looked at, at most (a hostile host can't make a merge do unbounded work).
    nonisolated public static let advertisedInputLimit = 16
    private static let logger = Logger(subsystem: "dev.percolator.client", category: "hosts")

    public private(set) var hosts: [RemoteHost] = []
    public private(set) var loadProblem: HostRegistryLoadProblem?
    /// Entries that failed validation on load (bad id/URL, duplicates, malformed), kept verbatim so a save doesn't
    /// destroy them or orphan their secrets: a newer app may understand them.
    private var droppedEntries: [Any] = []
    private let file: URL
    private let secrets: any SecretStore
    /// Called with a host's id after a saved change to it (its routes, pin, name or header flag), including hosts a
    /// link took a route from and hosts added. `HostsStore` refreshes that host's connection.
    public var hostChanged: ((String) -> Void)?

    /// Loads synchronously: a missing file is an empty registry; a corrupt one is moved aside; a newer or unreadable
    /// one is kept untouched and makes the registry read-only.
    public init(file: URL, secrets: any SecretStore) {
        self.file = file
        self.secrets = secrets
        load()
    }

    // MARK: Queries

    public func host(_ id: String) -> RemoteHost? { hosts.first { $0.id == id } }

    public func headers(for id: String) throws -> [String: String] {
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        guard host.hasHeaderSecrets else { return [:] }
        guard let data = try secrets.get(Self.headersAccount(id)) else { throw HostRegistryError.missingSecret }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    /// `headers(for:)` with the keychain read off the main actor (#651): the connector reads them on every (re)connect.
    public func readHeaders(for id: String) async throws -> [String: String] {
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        guard host.hasHeaderSecrets else { return [:] }
        return try await Self.readHeaders(secrets, account: Self.headersAccount(id))
    }

    @concurrent private nonisolated static func readHeaders(_ secrets: any SecretStore, account: String) async throws -> [String: String] {
        guard let data = try secrets.get(account) else { throw HostRegistryError.missingSecret }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    // MARK: Changes

    @discardableResult
    public func add(name: String, url: URL, headers: [String: String] = [:]) throws -> RemoteHost {
        try add(name: name, urls: [url], headers: headers)
    }

    /// Adds a host with 1...`maxRoutes` routes (the first is `url`). `pinnedKey` (base64, 32 bytes) is stored at
    /// add time, as when the host's key is known from an invitation. Every route is checked against every route of
    /// every host. `hostOrigin` marks all of them as reported by the host (an invitation link), not typed; such a
    /// link also takes a route another host holds only as host-origin (`reclaiming`).
    @discardableResult
    public func add(name: String, urls: [URL], pinnedKey: String? = nil, headers: [String: String] = [:],
                    hostOrigin: Bool = false, followsHostName: Bool = false, reportedName: String? = nil) throws -> RemoteHost {
        try checkWritable()
        let typed = try Self.validName(name)
        let name = followsHostName ? unused(typed, excluding: nil) : typed
        guard (1...Self.maxRoutes).contains(urls.count) else { throw HostRegistryError.invalidURL }
        for url in urls { try Self.validate(url) }
        if let pinnedKey { try Self.validate(key: pinnedKey) }
        try Self.validate(headers: headers)
        let before = hosts
        if hostOrigin { hosts = try reclaiming(urls, for: nil) }
        do { try validateRoutes(urls, excluding: nil) } catch {
            hosts = before
            throw error
        }
        var id = Self.makeID()
        while isTaken(id) { id = Self.makeID() }
        var host = RemoteHost(id: id, name: name, urls: urls, pinnedHostKey: pinnedKey, advertisedURLs: hostOrigin ? urls : [])
        host.followsHostName = followsHostName
        host.reportedName = reportedName.flatMap(Self.cleanedReport)
        if !headers.isEmpty {
            do { try secrets.set(try JSONEncoder().encode(headers), for: Self.headersAccount(id)) } catch {
                hosts = before
                throw error
            }
            host.hasHeaderSecrets = true
        }
        hosts.append(host)
        do { try save() } catch {
            hosts = before
            if host.hasHeaderSecrets { try? secrets.delete(Self.headersAccount(id)) }
            throw error
        }
        announce(changesSince: before)
        return host
    }

    /// Remembers the route that just worked so the next connect tries it first. A route that isn't one of the
    /// host's is ignored; an unknown host throws `unknownHost`; nothing is saved when it is already the last good one.
    public func recordGoodRoute(_ id: String, url: URL) throws {
        try checkWritable()
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        guard host.urls.contains(url), host.lastGoodURL != url else { return }
        try change(id) { $0.setLastGood(url) }
    }

    /// Replaces all of the host's routes (validated like `add`) as typed ones (none stays advertised); the last good
    /// route is kept only if still a route.
    public func updateRoutes(_ id: String, urls: [URL]) throws {
        try checkWritable()
        guard host(id) != nil else { throw HostRegistryError.unknownHost }
        try validateRoutes(urls, excluding: id)
        try change(id) {
            $0.setRoutes(urls)
            $0.setAdvertised([])  // the caller declares these routes, so all are typed
        }
    }

    /// Adds `urls` the host doesn't have yet after its own routes (in order, duplicates of its routes or of each
    /// other skipped), up to `maxRoutes` in all. Every URL is validated and checked against other hosts' routes before
    /// anything is saved; nothing new saves nothing.
    ///
    /// With `hostOrigin` (a fresh invitation link from the host) the link's routes replace the host's host-origin ones
    /// (never typed ones): typed routes, then the link's, then the old host-origin ones the link omits while there is
    /// room, the link's marked host-origin (one the host already has typed stays typed). A link route another host
    /// holds only as host-origin is taken from it (`reclaiming`).
    @discardableResult
    public func mergeRoutes(_ id: String, urls: [URL], hostOrigin: Bool = false) throws -> RemoteHost {
        try checkWritable()
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        for url in urls { try Self.validate(url) }
        let before = hosts
        if hostOrigin { hosts = try reclaiming(urls, for: id) }
        do {
            for url in urls { try checkDuplicate(url, excluding: id) }
        } catch {
            hosts = before
            throw error
        }
        let typed = host.urls.filter { !host.advertisedURLs.contains($0) }
        let routes: [URL]
        let advertised: [URL]
        if hostOrigin {
            routes = Self.merged(typed + urls + host.advertisedURLs)
            advertised = routes.filter { !typed.contains($0) }
        } else {
            routes = Self.merged(host.urls + urls)
            advertised = host.advertisedURLs
        }
        guard routes != host.urls || advertised != host.advertisedURLs, let index = hosts.firstIndex(where: { $0.id == id }) else {
            hosts = before
            return host
        }
        hosts[index].setRoutes(routes)
        hosts[index].setAdvertised(advertised)
        do { try save() } catch {
            hosts = before
            throw error
        }
        announce(changesSince: before)
        return self.host(id) ?? host
    }

    /// Applies the routes a host reported in its welcome. Usable ones (valid, not loopback, not another host's, no
    /// duplicates; only the first `advertisedInputLimit` entries are looked at, and at most `maxRoutes` are taken) give:
    /// the typed routes, then the listed ones in the host's order, then the previously host-origin ones the list omits
    /// (briefly absent, say), in their old order, while there is room in `maxRoutes` (listed ones win the slots).
    /// `carrying` (the route this connection is on), when host-origin and not listed, goes first among the listed
    /// ones so this advertisement never drops it; when listed it keeps the host's order. Nothing usable, or no change,
    /// saves nothing; the host always keeps at least one route.
    public func applyAdvertised(_ id: String, urls: [URL], carrying: URL?) throws {
        try checkWritable()
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        var candidates: [URL] = []
        var seen = Set<String>()
        for url in urls.prefix(Self.advertisedInputLimit) where candidates.count < Self.maxRoutes {
            guard (try? Self.validate(url)) != nil, !Self.isLoopback(url) else { continue }
            do { try checkDuplicate(url, excluding: id) } catch { continue }
            if seen.insert(Self.normalized(url)).inserted { candidates.append(url) }
        }
        if candidates.isEmpty { return }
        let typed = host.urls.filter { !host.advertisedURLs.contains($0) }
        var listed = candidates
        if let carrying, host.advertisedURLs.contains(carrying), !seen.contains(Self.normalized(carrying)) {
            listed.insert(carrying, at: 0)
        }
        let routes = Self.merged(typed + listed + host.advertisedURLs)
        guard !routes.isEmpty else { return }
        let advertised = routes.filter { !typed.contains($0) }
        if routes == host.urls, advertised == host.advertisedURLs { return }
        try change(id) {
            $0.setRoutes(routes)
            $0.setAdvertised(advertised)
        }
    }

    /// Stores the LAN subnets the host reported (#969, its link or welcome; cleaned); saves nothing when unchanged.
    public func setLANSubnets(_ id: String, _ subnets: [String]) throws {
        try checkWritable()
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        guard host.lanSubnets != RemoteNetwork.lanSubnets(subnets) else { return }
        try change(id) { $0.setLANSubnets(subnets) }
    }

    public func rename(_ id: String, name: String) throws {
        try checkWritable()
        let name = try Self.validName(name)
        try change(id) {
            $0.name = name
            $0.followsHostName = false
        }
    }

    /// Remembers what the host calls itself (#974: its link or `HostSettings.name`; cleaned, an empty one ignored) and,
    /// while the host follows it, takes it as the name. Saves nothing when unchanged.
    public func reportName(_ id: String, _ reported: String) throws {
        try checkWritable()
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        guard let reported = Self.cleanedReport(reported) else { return }
        let name = host.followsHostName ? unused(reported, excluding: id) : host.name
        guard host.reportedName != reported || host.name != name else { return }
        try change(id) {
            $0.reportedName = reported
            $0.name = name
        }
    }

    /// A name a host reported, cleaned; nil when nothing usable is left.
    private static func cleanedReport(_ reported: String) -> String? {
        try? validName(DeviceName.cleaned(reported).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `base`, or `base 2`, `base 3`… so no other host (This Mac's row included) has the name: names key the host rows.
    private func unused(_ base: String, excluding id: String?) -> String {
        let taken = Set((hosts.filter { $0.id != id }.map(\.name) + [String(localized: "This Mac")]).map { $0.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var stem = base
        var number = 2
        while true {
            let name = "\(stem) \(number)"
            if DeviceName.cleaned(name) != name, !stem.isEmpty {  // over the length or byte limit
                stem.removeLast()
            } else if taken.contains(name.lowercased()) {
                number += 1
            } else {
                return name
            }
        }
    }

    /// The pin and the header secrets are kept on purpose: the same host reached at a new address (a moved tunnel)
    /// stays trusted, and a different one fails the host-key check instead of silently connecting.
    public func updateURL(_ id: String, url: URL) throws {
        try checkWritable()
        guard host(id) != nil else { throw HostRegistryError.unknownHost }
        try Self.validate(url)
        try checkDuplicate(url, excluding: id, among: host(id)?.urls.dropFirst() ?? [])
        try change(id) { $0.url = url }
    }

    /// Replaces the host's header secrets; nil or empty clears them (and deletes the secret).
    public func setHeaders(_ id: String, headers: [String: String]?) throws {
        try update(id, headers: headers ?? [:])
    }

    /// Changes any of name, URL and header secrets at once (nil leaves a field alone; `headers: [:]` clears them).
    /// A name other than the current one stops following the host's; `followHostName` follows it again (#974).
    /// Everything is validated before anything is written, and one save applies it all: a failure changes nothing.
    /// The pin and (unless given) the header secrets are kept, as in `updateURL`.
    public func update(_ id: String, name: String? = nil, url: URL? = nil, headers: [String: String]? = nil,
                       followHostName: Bool = false) throws {
        try checkWritable()
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { throw HostRegistryError.unknownHost }
        let name = try name.map(Self.validName)
        if let url {
            try Self.validate(url)
            try checkDuplicate(url, excluding: id, among: hosts[index].urls.dropFirst())
        }
        if let headers { try Self.validate(headers: headers) }

        let before = hosts[index]
        let followed = followHostName ? before.reportedName.map { unused($0, excluding: id) } : nil
        let account = Self.headersAccount(id)
        // The secret goes in before the save (a saved host never points at a missing secret); rolled back on failure.
        var previousSecret: Data??
        if let headers, !headers.isEmpty {
            previousSecret = .some(try secrets.get(account))
            try secrets.set(try JSONEncoder().encode(headers), for: account)
        }
        if let name, name != before.name {
            hosts[index].name = name
            hosts[index].followsHostName = false
        }
        if followHostName {
            hosts[index].followsHostName = true
            if let followed { hosts[index].name = followed }
        }
        if let url { hosts[index].url = url }
        if let headers { hosts[index].hasHeaderSecrets = !headers.isEmpty }
        do { try save() } catch {
            hosts[index] = before
            switch previousSecret {
            case .some(.some(let data)): try? secrets.set(data, for: account)
            case .some(.none): try? secrets.delete(account)
            case .none: break
            }
            throw error
        }
        hostChanged?(id)
        // Cleared: deleted only once the host no longer claims it (a failure here leaves an unused secret, not a gap).
        if let headers, headers.isEmpty { try secrets.delete(account) }
    }

    /// The host is forgotten first, then its secrets are deleted: a failure there is thrown but leaves no host
    /// pointing at missing secrets.
    public func remove(_ id: String) throws {
        try checkWritable()
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { throw HostRegistryError.unknownHost }
        let removed = hosts.remove(at: index)
        do { try save() } catch {
            hosts.insert(removed, at: index)
            throw error
        }
        // The push key first (ADR 0033): pushes the host still sends must not decrypt, even if the headers' delete fails.
        let pushKey = Result { try secrets.delete(PushHostKeys.account(id)) }
        try secrets.delete(Self.headersAccount(id))
        try pushKey.get()
    }

    /// First contact: only when the host isn't pinned yet.
    public func pin(_ id: String, key: String) throws {
        try checkWritable()
        try Self.validate(key: key)
        guard let host = host(id) else { throw HostRegistryError.unknownHost }
        guard host.pinnedHostKey == nil else { throw HostRegistryError.alreadyPinned }
        try change(id) { $0.pinnedHostKey = key }
    }

    /// The person's explicit decision to accept a changed host key.
    public func trust(_ id: String, newKey: String) throws {
        try checkWritable()
        try Self.validate(key: newKey)
        try change(id) { $0.pinnedHostKey = newKey }
    }

    // MARK: Private

    private static func headersAccount(_ id: String) -> String { "headers.\(id)" }

    private static func makeID() -> String {
        "h-" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    }

    private func isTaken(_ id: String) -> Bool {
        hosts.contains { $0.id == id } || droppedEntries.contains { ($0 as? [String: Any])?["id"] as? String == id }
    }

    private static func isValidID(_ id: String) -> Bool {
        id.count == 10 && id.hasPrefix("h-") && id.dropFirst(2).allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Trimmed and non-empty, with nothing `DeviceName` would strip (controls, bidi and other format characters,
    /// line separators, excess combining marks), which would make the host list read differently from what it says.
    private static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, DeviceName.isClean(trimmed) else { throw HostRegistryError.invalidName }
        return trimmed
    }

    private static func validate(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
              let host = url.host(), !host.isEmpty,
              url.user() == nil, url.password() == nil, url.query() == nil, url.fragment() == nil else {
            throw HostRegistryError.invalidURL
        }
    }

    private static func validate(headers: [String: String]) throws {
        let separators = Set("()<>@,;:\\\"/[]?={}".unicodeScalars)
        for (name, value) in headers {
            // Names are RFC 9110 tokens: printable ASCII without spaces or separators.
            let nameOK = !name.isEmpty && name.unicodeScalars.allSatisfy {
                $0.isASCII && $0.value > 32 && $0.value < 127 && !separators.contains($0)
            }
            let valueOK = !value.unicodeScalars.contains { $0.properties.generalCategory == .control && $0 != "\t" }
            guard nameOK, valueOK else { throw HostRegistryError.invalidHeader }
        }
    }

    private static func validate(key: String) throws {
        guard let data = Data(base64Encoded: key), data.count == 32 else { throw HostRegistryError.invalidKey }
    }

    /// Loopback or unspecified in any spelling: `localhost` (any case, trailing dot), IPv4 `127/8` and `0/8` (also
    /// short forms like `127.1`), IPv6 `::1` and `::` (expanded, bracketed or IPv4-mapped).
    private static func isLoopback(_ url: URL) -> Bool {
        guard var host = url.host()?.lowercased() else { return false }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        var v4 = in_addr()
        if inet_aton(host, &v4) != 0 { return isLocalIPv4(UInt32(bigEndian: v4.s_addr)) }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) { return bytes[15] <= 1 }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return isLocalIPv4(bytes[12..<16].reduce(0) { $0 << 8 | UInt32($1) })
        }
        return false
    }

    private static func isLocalIPv4(_ address: UInt32) -> Bool {
        let first = address >> 24
        return first == 127 || first == 0
    }

    /// Scheme and host case-insensitive, default port (ws 80, wss 443) implied, no trailing slash.
    private static func normalized(_ url: URL) -> String {
        var path = url.path(percentEncoded: true)
        while path.hasSuffix("/") { path.removeLast() }
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "wss" ? 443 : 80)
        return "\(scheme)://\(url.host()?.lowercased() ?? ""):\(port)\(path)"
    }

    /// Duplicate of a route of any other host, or of one of `among` (the same host's other routes).
    private func checkDuplicate(_ url: URL, excluding id: String?, among own: ArraySlice<URL> = []) throws {
        let key = Self.normalized(url)
        if hosts.contains(where: { $0.id != id && $0.urls.contains { Self.normalized($0) == key } })
            || own.contains(where: { Self.normalized($0) == key }) {
            throw HostRegistryError.duplicateURL
        }
    }

    /// 1...`maxRoutes` valid URLs, no duplicates among them or with another host's routes.
    private func validateRoutes(_ urls: [URL], excluding id: String?) throws {
        guard (1...Self.maxRoutes).contains(urls.count) else { throw HostRegistryError.invalidURL }
        for url in urls { try Self.validate(url) }
        var seen = Set<String>()
        for url in urls {
            guard seen.insert(Self.normalized(url)).inserted else { throw HostRegistryError.duplicateURL }
            try checkDuplicate(url, excluding: id)
        }
    }

    private func checkWritable() throws {
        switch loadProblem {
        case .newerVersion, .unreadable: throw HostRegistryError.readOnly
        case .corrupt, nil: break
        }
    }

    private func change(_ id: String, _ edit: (inout RemoteHost) -> Void) throws {
        try checkWritable()
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { throw HostRegistryError.unknownHost }
        let before = hosts[index]
        edit(&hosts[index])
        do { try save() } catch {
            hosts[index] = before
            throw error
        }
        hostChanged?(id)
    }

    /// Calls `hostChanged` for every host that differs from (or is missing in) `before`.
    private func announce(changesSince before: [RemoteHost]) {
        for host in hosts where !before.contains(host) { hostChanged?(host.id) }
    }

    /// In order, normalized duplicates dropped (the first spelling wins), at most `maxRoutes`.
    private static func merged(_ urls: [URL]) -> [URL] {
        var routes: [URL] = []
        var taken = Set<String>()
        for url in urls where routes.count < maxRoutes && taken.insert(normalized(url)).inserted { routes.append(url) }
        return routes
    }

    /// For a link from the host: `hosts` with every one of `urls` that another host (not `id`) holds only as a
    /// host-origin route taken from it. One that host typed, or its last route, is `duplicateURL` (nothing changes).
    private func reclaiming(_ urls: [URL], for id: String?) throws -> [RemoteHost] {
        var next = hosts
        let keys = Set(urls.map(Self.normalized))
        for index in next.indices where next[index].id != id {
            let holder = next[index]
            let held = holder.urls.filter { keys.contains(Self.normalized($0)) }
            guard !held.isEmpty else { continue }
            guard held.allSatisfy(holder.advertisedURLs.contains), held.count < holder.urls.count else {
                throw HostRegistryError.duplicateURL
            }
            next[index].setRoutes(holder.urls.filter { !held.contains($0) })
        }
        return next
    }

    private func save() throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoded = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(hosts))
        let root: [String: Any] = ["version": Self.schemaVersion, "hosts": (encoded as? [Any] ?? []) + droppedEntries]
        try PrivateFile.write(try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes]), to: file)
    }

    private func load() {
        let data: Data
        do { data = try Data(contentsOf: file) } catch {
            if !PrivateFile.isMissing(error) {
                Self.logger.error("hosts.json can't be read: \(String(describing: error), privacy: .public)")
                loadProblem = .unreadable
            }
            return
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = root["version"] as? Int, let entries = root["hosts"] as? [Any] else {
            setAside()
            return
        }
        guard version <= Self.schemaVersion else {
            Self.logger.error("hosts.json is version \(version), newer than \(Self.schemaVersion); leaving it alone")
            loadProblem = .newerVersion(version)
            return
        }
        let decoder = PercolatorJSON.decoder()
        var seenIDs = Set<String>()
        var firstRoutes = Set<String>()
        var admitted: [RemoteHost] = []
        // First every host by its `url`, so another host's extra route never costs a host its place.
        for entry in entries {
            guard JSONSerialization.isValidJSONObject(entry),
                  let entryData = try? JSONSerialization.data(withJSONObject: entry),
                  var host = try? decoder.decode(RemoteHost.self, from: entryData),
                  Self.isValidID(host.id), (try? Self.validate(host.url)) != nil,
                  !seenIDs.contains(host.id), !firstRoutes.contains(Self.normalized(host.url)) else {
                Self.logger.error("hosts.json: an entry is invalid; ignoring it but keeping it in the file")
                droppedEntries.append(entry)
                continue
            }
            // A name that wouldn't pass today's checks (hand edits, older versions) shows as the URL's host instead.
            host.name = (try? Self.validName(host.name)) ?? host.url.host() ?? host.id
            seenIDs.insert(host.id)
            firstRoutes.insert(Self.normalized(host.url))
            admitted.append(host)
        }
        // Then the other routes: valid, neither any host's first route nor an earlier kept route, `maxRoutes` in all.
        var taken = firstRoutes
        for var host in admitted {
            var routes = [host.url]
            for extra in host.urls.dropFirst() where routes.count < Self.maxRoutes {
                guard (try? Self.validate(extra)) != nil, taken.insert(Self.normalized(extra)).inserted else { continue }
                routes.append(extra)
            }
            host.setRoutes(routes)  // also narrows `advertisedURLs` to the routes kept
            hosts.append(host)
        }
    }

    private func setAside() {
        Self.logger.error("hosts.json isn't a registry; moving it aside")
        loadProblem = .corrupt
        let aside = file.deletingLastPathComponent().appending(path: "\(file.lastPathComponent).corrupt-\(UUID().uuidString)")
        do { try FileManager.default.moveItem(at: file, to: aside) } catch {
            Self.logger.error("could not move hosts.json aside: \(String(describing: error), privacy: .public)")
        }
    }
}
