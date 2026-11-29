import Foundation
import PercolatorProtocol

/// Quick Look needs a file: the bytes of a stored attachment the person previews (#130), written to this launch's directory
/// under the app's temp dir (`<tmp>/PercolatorAttachmentPreviews/<bundle id>/<launch>/<sha>/<name>`; per bundle id so
/// Debug and Release never clear each other's). A cache: removed at quit, and any earlier
/// launch's (a crash skips the quit cleanup) at start. A remote host's copy is quarantined (#536).
@MainActor public final class AttachmentPreviewFiles {
    public static let base = FileManager.default.temporaryDirectory
        .appending(path: "PercolatorAttachmentPreviews", directoryHint: .isDirectory)
        .appending(path: Bundle.main.bundleIdentifier ?? "Percolator", directoryHint: .isDirectory)
    public static let shared = AttachmentPreviewFiles(root: base.appending(path: UUID().uuidString, directoryHint: .isDirectory))

    public let root: URL

    public init(root: URL) { self.root = root }

    /// The file holding `data` (written once per id, off the main actor). Its name is the attachment's last path
    /// component; a name that is empty or hidden (leading dot) becomes "attachment". `quarantine` (#536, a remote
    /// host's) marks it on every ask (an id This Mac cached first too); a file that can't be marked is removed, throws.
    public func file(for data: AttachmentData, quarantine: FileQuarantine = .none) async throws -> URL {
        try await Self.write(data, under: root, quarantine: quarantine)
    }

    /// `file(for:quarantine:)` for an attachment `host` stores: a remote host's copy is quarantined.
    public func file(for data: AttachmentData, from host: HostScope) async throws -> URL {
        try await file(for: data, quarantine: FileQuarantine.for(host.connection))
    }

    @concurrent private nonisolated static func write(_ data: AttachmentData, under root: URL, quarantine: FileQuarantine) async throws -> URL {
        try await write(data.data, named: data.info.name, in: root.appending(path: data.info.id.rawValue, directoryHint: .isDirectory),
                        quarantine: quarantine)
    }

    @concurrent private nonisolated static func write(_ bytes: Data, named raw: String, in directory: URL, quarantine: FileQuarantine) async throws -> URL {
        let last = raw.split(separator: "/").last.map(String.init) ?? ""
        let name = last.isEmpty || last.hasPrefix(".") ? "attachment" : last
        let url = directory.appending(path: name, directoryHint: .notDirectory)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try bytes.write(to: url, options: .atomic)
        }
        try quarantine.apply(to: url)
        return url
    }

    /// The file holding an unsent attachment's bytes (a photo, a paste), written once per `key`.
    func file(for bytes: Data, name: String, key: String) async throws -> URL {
        try await Self.write(bytes, named: name, in: root.appending(path: key, directoryHint: .isDirectory), quarantine: .none)
    }

    /// At quit: this launch's files.
    public func removeAll() { try? FileManager.default.removeItem(at: root) }

    /// At launch: every earlier launch's directory.
    public static func removeStale(base: URL = base) { try? FileManager.default.removeItem(at: base) }
}
