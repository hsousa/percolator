import Foundation

/// The files Share hands the share sheet (iOS, #479): a host's bytes written under the file's own name (the sheet and
/// Save to Files show it), each export in its own folder so a sheet still reading one keeps it. The owner removes them all
/// when it goes; the system purges the temporary folder anyway.
public struct SharedFileExport: Sendable {
    public let root: URL

    /// A fresh folder in the temporary directory.
    public init(root: URL = FileManager.default.temporaryDirectory.appending(path: "percolator-share-\(UUID().uuidString)", directoryHint: .isDirectory)) {
        self.root = root
    }

    /// The last component of `stored` (a workspace-relative or absolute path); "File" when there is none.
    public static func fileName(_ stored: String) -> String {
        let last = (stored as NSString).lastPathComponent
        return last.isEmpty || last == "/" || last == "." || last == ".." ? "File" : last
    }

    /// Writes `data` as `<root>/<uuid>/<fileName(name)>`.
    public func write(_ data: Data, name: String) throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: Self.fileName(name), directoryHint: .notDirectory)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Removes one export (its folder), written after its owner went.
    public func remove(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }
}
