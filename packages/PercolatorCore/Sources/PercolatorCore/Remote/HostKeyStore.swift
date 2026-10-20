import CryptoKit
import Foundation

enum HostKeyError: Error, Equatable {
    /// `host.key` exists but isn't 32 bytes. Never replaced automatically: a new key would unpair every device.
    case corrupt
}

/// The Mac's long-term Noise static key (`<home>/remote/host.key`, 32 raw bytes, 0600).
struct HostKeyStore {
    static func loadOrCreate(at url: URL) throws -> Curve25519.KeyAgreement.PrivateKey {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
            let data = try Data(contentsOf: url)
            guard data.count == 32 else { throw HostKeyError.corrupt }
            let key: Curve25519.KeyAgreement.PrivateKey
            do { key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) } catch { throw HostKeyError.corrupt }
            chmod(url.path, 0o600)
            return key
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(url.deletingLastPathComponent().path, 0o700)
        let key = Curve25519.KeyAgreement.PrivateKey()
        // Created 0600 from the start (inside the 0700 directory), then moved into place atomically.
        let temp = url.deletingLastPathComponent().appending(path: ".host.key.\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: key.rawRepresentation, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard chmod(temp.path, 0o600) == 0, rename(temp.path, url.path) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EPERM
            try? fm.removeItem(at: temp)
            throw POSIXError(code)
        }
        return key
    }
}
