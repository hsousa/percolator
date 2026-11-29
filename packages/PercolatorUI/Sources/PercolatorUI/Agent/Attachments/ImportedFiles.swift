import Foundation

/// Copies of files the person picked or pasted on iOS, whose URLs are readable only while their security scope is held
/// (or only inside a callback): uploads read the copy, so retries and resizes keep working. Under the app's temp dir, one
/// directory per launch; earlier launches' are removed at start.
public struct ImportedFiles: Sendable {
    public static let base = FileManager.default.temporaryDirectory
        .appending(path: "PercolatorImports", directoryHint: .isDirectory)
        .appending(path: Bundle.main.bundleIdentifier ?? "Percolator", directoryHint: .isDirectory)
    public static let shared = ImportedFiles(root: base.appending(path: UUID().uuidString, directoryHint: .isDirectory))

    let root: URL

    /// A copy of `url` under its own directory, keeping its name. Throws for a folder or an unreadable file.
    func copy(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = directory.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        do {
            try Self.coordinatedCopy(url, to: copy)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return copy
    }

    /// A coordinated read: a file provider's file (iCloud Drive) may not be downloaded yet.
    private static func coordinatedCopy(_ url: URL, to copy: URL) throws {
        var refusal: NSError?
        var result: Result<Void, any Error> = .success(())
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &refusal) { readable in
            result = Result { try FileManager.default.copyItem(at: readable, to: copy) }
        }
        if let refusal { throw refusal }
        try result.get()
    }

    /// `copy` for each URL, in order, off the main actor.
    @concurrent func stage(_ urls: [URL]) async -> (copies: [URL], failed: Int) {
        let copies = urls.compactMap { try? copy($0) }
        return (copies, urls.count - copies.count)
    }

    /// At launch: every earlier launch's directory.
    public static func removeStale() { removeStale(base: base) }

    static func removeStale(base: URL) { try? FileManager.default.removeItem(at: base) }
}
