import Foundation
import PercolatorProtocol

/// Writes the `remote` section of the global `config.json` through `ConfigFileEditor`: its keys are edited in place
/// in one write, keeping comments, key order and every other key. A fresh file is created 0600 in a 0700 directory; an
/// existing file keeps its mode.
struct RemoteConfigWriter: Sendable {
    let file: URL

    /// `configFileInvalid` when the file doesn't parse, isn't an object, has a non-object `remote`, or is a symbolic link
    /// or not a regular file; `internalError` for I/O. The file is then untouched. Under `GlobalConfigWrites` (a
    /// concurrent `host.setSetting` can't lose this change, nor this one its).
    func write(_ remote: ResolvedRemote) throws(ProtocolError) {
        let edits: [(keyPath: [String], value: ConfigFileEditor.JSONValue?)] = [
            (["remote", "enabled"], .bool(remote.enabled)),
            (["remote", "bind"], .array(remote.bind.map { .string($0) })),
            (["remote", "port"], .int(Int(remote.port))),
            (["remote", "invitationOnly"], .bool(remote.invitationOnly)),
            // Removed while there are none: a file from before #967 stays as it was.
            (["remote", "networks"], remote.networks.isEmpty ? nil : .array(remote.networks.map { .string($0) })),
        ]
        let file = file
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try GlobalConfigWrites.run { try ConfigFileEditor.apply(file: file, edits: edits, newFileMode: 0o600) }
        } catch let error as ConfigFileEditor.EditError {
            throw SessionManager.protocolError(error, file: file)
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't write \(file.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
