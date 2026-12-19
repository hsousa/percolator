import Darwin
import Foundation
import PercolatorProtocol

/// Where a panel is defined (ADR 0050). A project panel needs the person's approval of its folder; the others don't.
enum PanelSource: String, Sendable, Equatable {
    /// Shipped with Percolator, read-only.
    case bundled
    /// `<home>/panels`: the person's, every session on this host.
    case host
    /// `<checkout>/.percolator/panels`: the project's, only its own sessions.
    case project
}

/// One panel folder found by `PanelCatalog`: its name is the folder's.
struct PanelDefinition: Sendable, Equatable {
    var name: String
    var folder: URL
    var source: PanelSource
    /// The parsed `panel.json`, or why it doesn't parse (the panel is listed and opens, showing that error).
    var manifest: Result<PanelManifest, PanelManifestError>
}

/// Finds panels (ADR 0050): bundled, then host, then the session's checkout; a later source wins by name, so a project
/// panel shadows a host one and a host one a bundled one. Scope: host and bundled panels exist in every session, a
/// project panel only in sessions whose checkout holds it. A panel folder is a real directory (never a symlink) whose
/// name `PanelTabs.validate` accepts. Blocking reads: call off the cooperative pool.
struct PanelCatalog: Sendable {
    /// Relative to a session's checkout.
    static let projectFolder = ".percolator/panels"

    var bundled: URL?
    var host: URL

    static func projectPanels(in checkout: URL) -> URL {
        checkout.appending(path: projectFolder, directoryHint: .isDirectory)
    }

    /// Every panel a session in `checkout` (nil: none) sees, by name.
    func definitions(checkout: URL?) -> [String: PanelDefinition] {
        var found: [String: PanelDefinition] = [:]
        for (folder, source) in roots(checkout: checkout) {
            for definition in Self.scan(folder, source: source) { found[definition.name] = definition }
        }
        return found
    }

    /// The panel `name` a session in `checkout` sees, nil when there is none.
    func definition(named name: String, checkout: URL?) -> PanelDefinition? {
        guard (try? PanelTabs.validate(name: name)) != nil else { return nil }
        for (root, source) in roots(checkout: checkout).reversed() {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            if Self.isRealDirectory(folder) { return Self.load(name: name, folder: folder, source: source) }
        }
        return nil
    }

    /// One scope's own panels for Settings (#1429), by name: bundled and host (`checkout` nil), else only `checkout`'s,
    /// each with the source of the weaker panel of its name it replaces.
    func scope(checkout: URL?) -> [(definition: PanelDefinition, shadows: PanelSource?)] {
        var found: [String: PanelDefinition] = [:]
        var shadows: [String: PanelSource] = [:]
        for (folder, source) in roots(checkout: checkout) {
            for definition in Self.scan(folder, source: source) {
                if let weaker = found[definition.name]?.source { shadows[definition.name] = weaker }
                found[definition.name] = definition
            }
        }
        return found.values
            .filter { checkout == nil || $0.source == .project }
            .sorted { $0.name < $1.name }
            .map { ($0, shadows[$0.name]) }
    }

    /// The folders panels come from, weakest first.
    func roots(checkout: URL?) -> [(URL, PanelSource)] {
        var roots: [(URL, PanelSource)] = []
        if let bundled { roots.append((bundled, .bundled)) }
        roots.append((host, .host))
        if let checkout { roots.append((Self.projectPanels(in: checkout), .project)) }
        return roots
    }

    private static func scan(_ root: URL, source: PanelSource) -> [PanelDefinition] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            guard (try? PanelTabs.validate(name: name)) != nil, !name.hasPrefix(".") else { return nil }
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard isRealDirectory(folder) else { return nil }
            return load(name: name, folder: folder, source: source)
        }
    }

    private static func load(name: String, folder: URL, source: PanelSource) -> PanelDefinition {
        let file = folder.appending(path: PanelManifest.fileName)
        let manifest: Result<PanelManifest, PanelManifestError>
        if let data = readRegularFile(file, limit: PanelManifest.maxBytes + 1) {
            manifest = Result { () throws(PanelManifestError) in try PanelManifest.parse(data) }
        } else {
            manifest = .failure(.missing)
        }
        return PanelDefinition(name: name, folder: folder, source: source, manifest: manifest)
    }

    static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// A regular file's first `limit` bytes (never through a symlink); nil when it isn't one or can't be read. Opened
    /// non-blocking: a FIFO named `panel.json` would otherwise block the open forever.
    private static func readRegularFile(_ url: URL, limit: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? handle.read(upToCount: limit) ?? Data()
    }
}
