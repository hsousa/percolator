import CryptoKit
import Foundation
import PercolatorProtocol

/// Customize, Compare and Reset to Bundled (#1430, ADR 0050). A copy in the host's panels replaces the bundled panel of its
/// name; the bundled files it came from are kept in `origins/<name>` (never in the copy, which is the person's), because
/// the daemon overwrites `bundled-panels` at the next version. An origin counts only for the copy that carries its mark
/// (`PanelCopy.mark(of:)`), so one left behind says nothing about a panel made later under its name, and a copy that was
/// away (moved, in the Trash, on an unmounted volume) finds it again; the next Customize of the name replaces it.
/// Blocking: run it off the cooperative pool.
struct PanelCustomizer: Sendable {
    typealias Files = [String: Data]

    let catalog: PanelCatalog
    /// `<home>/panel-origins`.
    let origins: URL
    /// Moves a folder to the Trash (a fake in tests).
    let trash: @Sendable (URL) throws -> Void
    /// One operation at a time: a copy and its origin change together.
    private let lock = NSLock()

    init(catalog: PanelCatalog, origins: URL, trash: @escaping @Sendable (URL) throws -> Void) {
        self.catalog = catalog
        self.origins = origins
        self.trash = trash
    }

    static let moveToTrash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// How the panel `definition` stands to the bundled one of its name; nil when there is nothing to offer.
    func customization(of definition: PanelDefinition) -> PanelCustomization? {
        switch definition.source {
        case .bundled: return .bundled
        case .project: return nil
        case .host:
            lock.lock()
            defer { lock.unlock() }
            guard let bundled = bundledFiles(definition.name) else { return nil }
            guard let origin = originFiles(definition.name) else { return .replaced }
            return origin == bundled ? .customized : .outdated
        }
    }

    /// Copies the bundled panel `name` to the host, recording the version it came from. The record goes first: cut short,
    /// it leaves an origin no copy carries the mark of, never a copy without its origin.
    func customize(_ name: String) throws(ProtocolError) {
        lock.lock()
        defer { lock.unlock() }
        guard let bundled = bundledFolder(name) else { throw Self.noBundled(name) }
        guard !PanelCopy.entryExists(catalog.host.appending(path: name)) else { throw Self.refusal(.exists, name: name) }
        let mark = UUID().uuidString
        do {
            try PanelCopy.copy(bundled, to: origins, name: name, replacing: true, mark: mark)
            try PanelCopy.copy(bundled, to: catalog.host, name: name, mark: mark)
        } catch {
            throw Self.refusal(error, name: name)
        }
    }

    /// What changed in the bundled panel since the host's copy was made from it.
    func compare(_ name: String) throws(ProtocolError) -> PanelComparison {
        lock.lock()
        defer { lock.unlock() }
        let (origin, bundled) = try customized(name)
        return PanelComparison(panel: name, version: Self.version(bundled), files: PanelDiff.changes(from: origin, to: bundled))
    }

    /// The bundled panel at `version` was seen: the copy counts as made from it.
    func keep(_ name: String, version: String) throws(ProtocolError) {
        lock.lock()
        defer { lock.unlock() }
        let (_, bundled) = try customized(name)
        guard Self.version(bundled) == version, let folder = bundledFolder(name) else {
            throw ProtocolError(code: .invalidRequest, message: "The bundled \(name) changed again; compare it again")
        }
        do {
            try PanelCopy.copy(folder, to: origins, name: name, replacing: true, mark: PanelCopy.mark(of: originFolder(name)))
        } catch {
            throw Self.refusal(error, name: name)
        }
    }

    /// Moves the host's panel `name` to the Trash, so the bundled one is back.
    func reset(_ name: String) throws(ProtocolError) {
        lock.lock()
        defer { lock.unlock() }
        guard bundledFolder(name) != nil else { throw Self.noBundled(name) }
        guard let copy = hostFolder(name) else {
            throw ProtocolError(code: .panelNotFound, message: "This host has no \(name) panel of its own")
        }
        do {
            try trash(copy)
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't move \(name) to the Trash: \(error.localizedDescription)")
        }
    }

    // MARK: Files

    private func customized(_ name: String) throws(ProtocolError) -> (origin: Files, bundled: Files) {
        guard let bundled = bundledFiles(name) else { throw Self.noBundled(name) }
        guard let origin = originFiles(name) else {
            throw ProtocolError(code: .invalidRequest, message: "This host's \(name) wasn't made by Customize, so there is nothing to compare it with")
        }
        return (origin, bundled)
    }

    private func bundledFolder(_ name: String) -> URL? { catalog.bundled.flatMap { Self.folder(name, in: $0) } }
    private func hostFolder(_ name: String) -> URL? { Self.folder(name, in: catalog.host) }
    private func originFolder(_ name: String) -> URL { origins.appending(path: name, directoryHint: .isDirectory) }

    private func bundledFiles(_ name: String) -> Files? { bundledFolder(name).flatMap(Self.files) }
    /// The bundled files the host's panel `name` was made from; nil when it carries no mark, or another copy's.
    private func originFiles(_ name: String) -> Files? {
        guard let copy = hostFolder(name), let mark = PanelCopy.mark(of: copy), let origin = Self.folder(name, in: origins),
              PanelCopy.mark(of: origin) == mark else { return nil }
        return Self.files(origin)
    }

    /// A panel's folder in `root`: a valid name and a real directory, as `PanelCatalog` lists them.
    private static func folder(_ name: String, in root: URL) -> URL? {
        guard (try? PanelTabs.validate(name: name)) != nil, !name.hasPrefix(".") else { return nil }
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        return PanelCatalog.isRealDirectory(folder) ? folder : nil
    }

    /// Nil when it can't be read or holds no `panel.json` (a damaged origin).
    private static func files(_ folder: URL) -> Files? {
        guard let files = try? BundledPanels.regularFiles(in: folder), files[PanelManifest.fileName] != nil else { return nil }
        return files
    }

    /// A digest of names and bytes.
    static func version(_ files: Files) -> String {
        var hasher = SHA256()
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            hasher.update(data: Data("\(name)\0\(data.count)\0".utf8))
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func noBundled(_ name: String) -> ProtocolError {
        ProtocolError(code: .panelNotFound, message: "There's no bundled panel named \(name)")
    }

    private static func refusal(_ failure: PanelCopy.Failure, name: String) -> ProtocolError {
        switch failure {
        case .exists: ProtocolError(code: .fileExists, message: "This host's panels folder already has a \(name)")
        case .tooLarge: ProtocolError(code: .fileTooLarge, message: "\(name) is too large to copy")
        case .unreadable: ProtocolError(code: .internalError, message: "Couldn't read the folder of \(name)")
        case .changed: ProtocolError(code: .internalError, message: "\(name) changed while it was copied; try again")
        case .failed(let reason): ProtocolError(code: .internalError, message: "Couldn't copy \(name): \(reason)")
        }
    }
}
