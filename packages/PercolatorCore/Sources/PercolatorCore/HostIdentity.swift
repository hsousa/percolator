import Foundation
import PercolatorProtocol

/// The daemon's stable HostID, derived from the machine name once and persisted in `host.json`.
public enum HostIdentity {
    private struct Stored: Codable {
        var id: HostID
    }

    public static func loadOrCreate(paths: PercolatorPaths, hostName: String = ProcessInfo.processInfo.hostName) throws -> HostID {
        if let data = try? Data(contentsOf: paths.hostFile),
           let stored = try? PercolatorJSON.decoder().decode(Stored.self, from: data) {
            return stored.id
        }
        let base = hostName.hasSuffix(".local") ? String(hostName.dropLast(".local".count)) : hostName
        let id = HostID(rawValue: Slug.make(base, fallback: "host"))
        try PercolatorJSON.encoder().encode(Stored(id: id)).write(to: paths.hostFile, options: .atomic)
        return id
    }
}
