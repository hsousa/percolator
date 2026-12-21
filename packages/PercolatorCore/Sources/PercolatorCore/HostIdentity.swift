import Foundation
import PercolatorProtocol

/// The daemon's stable HostID, derived from the machine name once and persisted in `host.json`. A file, not a database
/// row: every id and paired client depends on it, so it holds for a daemon running without its database. A Debug daemon's
/// new id ends in `-dev`, so it never equals the Release daemon's on the same Mac; a stored id is never changed.
public enum HostIdentity {
    private struct Stored: Codable {
        var id: HostID
    }

    public static func loadOrCreate(
        paths: PercolatorPaths, hostName: String = ProcessInfo.processInfo.hostName, debug: Bool = PercolatorHome.isDebugBuild
    ) throws -> HostID {
        if let data = try? Data(contentsOf: paths.hostFile),
           let stored = try? PercolatorJSON.decoder().decode(Stored.self, from: data) {
            return stored.id
        }
        let base = hostName.hasSuffix(".local") ? String(hostName.dropLast(".local".count)) : hostName
        let id = HostID(rawValue: Slug.make(base, fallback: "host") + (debug ? "-dev" : ""))
        try PercolatorJSON.encoder().encode(Stored(id: id)).write(to: paths.hostFile, options: .atomic)
        return id
    }
}
