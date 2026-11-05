import Darwin
import Foundation
import PercolatorProtocol

/// Writes the `remote` section of the global `config.json`, keeping every other key. The file is read as JSON5 and written
/// back as plain JSON (comments are lost), atomically and 0600.
struct RemoteConfigWriter: Sendable {
    let file: URL

    /// Throws `ProtocolError(.invalidRequest)` when the existing file doesn't parse; the file is then untouched. Under
    /// `GlobalConfigWrites` (a concurrent `host.setSetting` can't lose this change, nor this one its).
    func write(_ remote: ResolvedRemote) throws {
        try GlobalConfigWrites.run { try writeUnlocked(remote) }
    }

    private func writeUnlocked(_ remote: ResolvedRemote) throws {
        var object: [String: Any] = [:]
        if let data = try readExisting(), !data.isEmpty {
            do {
                let parsed = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed, .mutableContainers])
                guard let dictionary = parsed as? [String: Any] else {
                    throw ProtocolError(code: .invalidRequest, message: "config.json can't be read: it is not a JSON object")
                }
                object = dictionary
            } catch let error as ProtocolError {
                throw error
            } catch {
                throw ProtocolError(code: .invalidRequest, message: "config.json can't be read: \(error.localizedDescription)")
            }
        }
        var section: [String: Any] = [:]
        if let existing = object["remote"] {
            guard let dictionary = existing as? [String: Any] else {
                throw ProtocolError(code: .invalidRequest, message: "remote in config.json is not an object")
            }
            section = dictionary
        }
        section["enabled"] = remote.enabled
        section["bind"] = remote.bind
        section["port"] = Int(remote.port)
        section["invitationOnly"] = remote.invitationOnly
        object["remote"] = section
        guard JSONSerialization.isValidJSONObject(object) else {
            throw ProtocolError(code: .invalidRequest, message: "config.json has values that can't be written as JSON")
        }
        let output = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try PrivateFile.write(output, to: file)
    }

    /// The file's bytes, or nil when it doesn't exist; any other read failure is an error (the file must never be replaced then).
    private func readExisting() throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return nil
        } catch {
            throw ProtocolError(code: .invalidRequest, message: "config.json can't be read: \(error.localizedDescription)")
        }
    }
}
