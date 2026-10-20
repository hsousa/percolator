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
    private static let schemaVersion = 1
    private static let logger = Logger(subsystem: "dev.percolator.client", category: "hosts")

    public private(set) var hosts: [RemoteHost] = []
    public private(set) var loadProblem: HostRegistryLoadProblem?
    /// Entries that failed validation on load (bad id/URL, duplicates, malformed), kept verbatim so a save doesn't
    /// destroy them or orphan their secrets: a newer app may understand them.
    private var droppedEntries: [Any] = []
    private let file: URL
    private let secrets: any SecretStore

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

    // MARK: Changes

    @discardableResult
    public func add(name: String, url: URL, headers: [String: String] = [:]) throws -> RemoteHost {
        try checkWritable()
        let name = try Self.validName(name)
        try Self.validate(url)
        try Self.validate(headers: headers)
        try checkDuplicate(url, excluding: nil)
        var id = Self.makeID()
        while isTaken(id) { id = Self.makeID() }
        var host = RemoteHost(id: id, name: name, url: url)
        if !headers.isEmpty {
            try secrets.set(try JSONEncoder().encode(headers), for: Self.headersAccount(id))
            host.hasHeaderSecrets = true
        }
        hosts.append(host)
        do { try save() } catch {
            hosts.removeLast()
            if host.hasHeaderSecrets { try? secrets.delete(Self.headersAccount(id)) }
            throw error
        }
        return host
    }

    public func rename(_ id: String, name: String) throws {
        try checkWritable()
        let name = try Self.validName(name)
        try change(id) { $0.name = name }
    }

    /// The pin and the header secrets are kept on purpose: the same host reached at a new address (a moved tunnel)
    /// stays trusted, and a different one fails the host-key check instead of silently connecting.
    public func updateURL(_ id: String, url: URL) throws {
        try checkWritable()
        guard host(id) != nil else { throw HostRegistryError.unknownHost }
        try Self.validate(url)
        try checkDuplicate(url, excluding: id)
        try change(id) { $0.url = url }
    }

    /// Replaces the host's header secrets; nil or empty clears them (and deletes the secret).
    public func setHeaders(_ id: String, headers: [String: String]?) throws {
        try update(id, headers: headers ?? [:])
    }

    /// Changes any of name, URL and header secrets at once (nil leaves a field alone; `headers: [:]` clears them).
    /// Everything is validated before anything is written, and one save applies it all: a failure changes nothing.
    /// The pin and (unless given) the header secrets are kept, as in `updateURL`.
    public func update(_ id: String, name: String? = nil, url: URL? = nil, headers: [String: String]? = nil) throws {
        try checkWritable()
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { throw HostRegistryError.unknownHost }
        let name = try name.map(Self.validName)
        if let url {
            try Self.validate(url)
            try checkDuplicate(url, excluding: id)
        }
        if let headers { try Self.validate(headers: headers) }

        let before = hosts[index]
        let account = Self.headersAccount(id)
        // The secret goes in before the save (a saved host never points at a missing secret); rolled back on failure.
        var previousSecret: Data??
        if let headers, !headers.isEmpty {
            previousSecret = .some(try secrets.get(account))
            try secrets.set(try JSONEncoder().encode(headers), for: account)
        }
        if let name { hosts[index].name = name }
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
        try secrets.delete(Self.headersAccount(id))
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

    /// Trimmed and non-empty, without control characters or bidi marks, embeddings, overrides and isolates (which
    /// would make the host list read differently from what it says).
    private static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.unicodeScalars.contains(where: isUnsafeInName) else { throw HostRegistryError.invalidName }
        return trimmed
    }

    private static func isUnsafeInName(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.generalCategory == .control { return true }
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return true
        default: return false
        }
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

    /// Scheme and host case-insensitive, default port (ws 80, wss 443) implied, no trailing slash.
    private static func normalized(_ url: URL) -> String {
        var path = url.path(percentEncoded: true)
        while path.hasSuffix("/") { path.removeLast() }
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "wss" ? 443 : 80)
        return "\(scheme)://\(url.host()?.lowercased() ?? ""):\(port)\(path)"
    }

    private func checkDuplicate(_ url: URL, excluding id: String?) throws {
        let key = Self.normalized(url)
        if hosts.contains(where: { $0.id != id && Self.normalized($0.url) == key }) { throw HostRegistryError.duplicateURL }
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
            let nsError = error as NSError
            let missing = nsError.code == NSFileReadNoSuchFileError
                || (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(ENOENT)
            if !missing {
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
        var seenURLs = Set<String>()
        for entry in entries {
            guard JSONSerialization.isValidJSONObject(entry),
                  let entryData = try? JSONSerialization.data(withJSONObject: entry),
                  var host = try? decoder.decode(RemoteHost.self, from: entryData),
                  Self.isValidID(host.id), (try? Self.validate(host.url)) != nil,
                  !seenIDs.contains(host.id), !seenURLs.contains(Self.normalized(host.url)) else {
                Self.logger.error("hosts.json: an entry is invalid; ignoring it but keeping it in the file")
                droppedEntries.append(entry)
                continue
            }
            // A name that wouldn't pass today's checks (hand edits, older versions) shows as the URL's host instead.
            host.name = (try? Self.validName(host.name)) ?? host.url.host() ?? host.id
            seenIDs.insert(host.id)
            seenURLs.insert(Self.normalized(host.url))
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
