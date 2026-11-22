import Foundation
import PercolatorClient
import PercolatorProtocol

/// The palette's Files section (#865): `files.search` in the window's session, asked only on its host (the window's)
/// and only while that host is in scope. ↵ opens a preview, ⌘↵ reveals the file in the Files tab.
@MainActor public final class FilesPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "files", title: paletteText("Files"), order: 60, isAsync: true)
    /// The most rows shown (the daemon lists up to `FileSearchResult.maxPaths`).
    public static let maxRows = 20

    public let id = "files"
    public let sections = [FilesPalettePlugin.section]
    public let scopes = [PaletteScope(id: "files", title: paletteText("Files"), sections: ["files"])]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    public func asyncItems(matching query: String, on host: HostRef, in context: PaletteContext) async -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard let session = context.session, host == context.windowHost, !trimmed.isEmpty,
              let paths = await source.searchFiles(trimmed, in: session, on: host) else { return [] }
        let actions = actions
        return paths.prefix(Self.maxRows).map { path in
            let name = (path as NSString).lastPathComponent
            let folder = (path as NSString).deletingLastPathComponent
            return PaletteItem(
                id: "file:\(host.rawValue):\(session):\(path)", title: name.isEmpty ? path : name, subtitle: folder.isEmpty ? nil : folder,
                symbol: "doc", section: Self.section.id, keywords: [path], actions: [
                    PaletteAction(id: "open", title: paletteText("Open Preview"), symbol: "eye") {
                        actions.openFile(path, in: session, on: host, reveal: false)
                    },
                    PaletteAction(id: "reveal", title: paletteText("Reveal in Files"), symbol: "folder") {
                        actions.openFile(path, in: session, on: host, reveal: true)
                    },
                ])
        }
    }
}
