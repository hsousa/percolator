#if os(macOS)
import CoreServices
#endif
import Foundation
import PercolatorClient

/// Marks a file this Mac wrote from a remote host's bytes (#536, ADR 0007) with `com.apple.quarantine`, so Gatekeeper
/// checks it on first open like any download: Save… of a preview or picture, a remote simulator's screenshot, a Quick
/// Look copy of a stored attachment. `origin` nil (This Mac, or the person switched it off for the host) marks nothing.
/// iOS has no Gatekeeper: marking is a no-op there.
public struct FileQuarantine: Sendable {
    /// Couldn't mark the file: it was removed, never left unmarked.
    public struct Failure: LocalizedError, Equatable {
        public let name: String
        public init(name: String) { self.name = name }
        public var errorDescription: String? {
            String(localized: "\(name) couldn't be marked as downloaded from a remote host, so it wasn't kept.", bundle: #bundle)
        }
    }

    /// Where the bytes came from: the host's route as `scheme://host[:port]`; nil marks nothing.
    public let origin: URL?
    let mark: @Sendable (URL, URL) throws -> Void

    /// Marks nothing (This Mac).
    public static let none = FileQuarantine(origin: nil)

    /// `mark` is a seam for tests (default `setQuarantine`).
    public init(origin: URL?, mark: @escaping @Sendable (URL, URL) throws -> Void = Self.setQuarantine) {
        self.origin = origin
        self.mark = mark
    }

    /// What files from `connection` get: its origin unless it is This Mac or switched off in `defaults`.
    @MainActor public static func `for`(_ connection: HostConnection, defaults: UserDefaults = .standard) -> FileQuarantine {
        guard let remote = connection.remote, FileQuarantineSetting.isOn(for: remote.id, defaults: defaults) else { return .none }
        return FileQuarantine(origin: origin(of: remote))
    }

    /// The route last used (else the first) as `scheme://host[:port]`: no user, path, query or fragment (a route may
    /// carry a token there).
    public static func origin(of remote: RemoteHost) -> URL? {
        origin(of: remote.lastGoodURL ?? remote.url)
    }

    static func origin(of route: URL) -> URL? {
        guard let source = URLComponents(url: route, resolvingAgainstBaseURL: false),
              let scheme = source.scheme, let host = source.percentEncodedHost, !host.isEmpty else { return nil }
        var stripped = URLComponents()
        stripped.scheme = scheme
        stripped.percentEncodedHost = host
        stripped.port = source.port
        return stripped.url
    }

    /// Marks `file` when there is an origin and it isn't quarantined yet (a cached copy asked again keeps its record). A
    /// file that can't be marked is removed and `Failure` thrown.
    public func apply(to file: URL) throws {
        guard let origin, !Self.isQuarantined(file) else { return }
        do {
            try mark(file, origin)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw Failure(name: file.lastPathComponent)
        }
    }

    /// Whether `file` already carries `com.apple.quarantine` (always false on iOS).
    public static func isQuarantined(_ file: URL) -> Bool {
        #if os(macOS)
        getxattr(file.path(percentEncoded: false), "com.apple.quarantine", nil, 0, 0, 0) >= 0
        #else
        false
        #endif
    }

    /// The system's quarantine record (LaunchServices keys): an "other download" by this app from `origin` (the xattr
    /// holds type, agent, time and event id; LaunchServices keeps the origin URL out of it).
    public static func setQuarantine(_ file: URL, origin: URL) throws {
        #if os(macOS)
        let bundle = Bundle.main
        var properties: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Percolator",
            kLSQuarantineOriginURLKey as String: origin,
        ]
        if let id = bundle.bundleIdentifier { properties[kLSQuarantineAgentBundleIdentifierKey as String] = id }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        var target = file
        try target.setResourceValues(values)
        #endif
    }
}

/// This Mac's per-host switch for `FileQuarantine` (Settings > Hosts > Edit…), on by default. Kept here, never on the
/// host: a host must not be able to switch off its own quarantine.
public enum FileQuarantineSetting {
    /// Remote host ids switched off.
    public static let storageKey = "quarantineOffHosts"

    public static func isOn(for hostID: String, defaults: UserDefaults = .standard) -> Bool {
        !off(defaults).contains(hostID)
    }

    public static func set(_ isOn: Bool, for hostID: String, defaults: UserDefaults = .standard) {
        var ids = off(defaults)
        if isOn { ids.remove(hostID) } else { ids.insert(hostID) }
        if ids.isEmpty { defaults.removeObject(forKey: storageKey) } else { defaults.set(ids.sorted(), forKey: storageKey) }
    }

    /// A removed host: its switch goes too (re-adding it starts on).
    public static func forget(_ hostID: String, defaults: UserDefaults = .standard) { set(true, for: hostID, defaults: defaults) }

    private static func off(_ defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: storageKey) ?? [])
    }
}
