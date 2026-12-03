import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// "Save a Copy…" of a file the editor can't save over (#1175): a folder browser over the session's workspace
/// (`files.list`, so it works on any host), a name, and the replace confirmation when the name is taken. Both apps' sheets
/// draw it; `save` is the editor's `EditorSession.saveCopy`.
@MainActor @Observable
public final class SaveCopyModel {
    public enum Phase: Equatable, Sendable {
        case editing, saving
        /// The name is taken: the sheet asks before replacing it.
        case confirmReplace
        case failed(String)
    }

    public struct Crumb: Equatable, Sendable, Identifiable {
        public var name: String
        /// Workspace-relative; `""` = the root.
        public var path: String
        public var id: String { path }
    }

    /// The folder shown, workspace-relative (`""` = the root).
    public private(set) var folder = ""
    /// Its subfolders' names (symlinks excluded: a copy never goes through one).
    public private(set) var folders: [String] = []
    public private(set) var isLoading = false
    /// Why the folder couldn't be listed; nil when it was.
    public private(set) var listingError: String?
    public var name: String {
        didSet { if case .failed = phase { phase = .editing } }
    }
    public private(set) var phase = Phase.editing

    @ObservationIgnored private let sourcePath: String
    @ObservationIgnored private let list: @Sendable (String) async throws -> FileListing
    @ObservationIgnored private let save: (String, Bool) async throws -> Void
    /// +1 per listing: only the newest answer applies.
    @ObservationIgnored private var listing = 0
    /// `load` ran: a sheet shown again keeps the folder browsed to.
    @ObservationIgnored private var loaded = false

    /// `sourcePath` as the preview tab stores it (workspace-relative, or absolute / `~/…` outside it).
    public init(
        sourcePath: String, list: @escaping @Sendable (String) async throws -> FileListing,
        save: @escaping (String, Bool) async throws -> Void
    ) {
        self.sourcePath = sourcePath
        self.list = list
        self.save = save
        name = Self.copyName(FilePreviewPresentation.name(sourcePath))
    }

    /// `notes.txt` -> `notes copy.txt`; `Makefile` -> `Makefile copy`; `.env` -> `.env copy`.
    static func copyName(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name + " copy" }
        return name[..<dot] + " copy" + name[dot...]
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why `name` can't name a file; nil when it can (or is still empty).
    public var nameProblem: String? {
        let name = trimmedName
        if name == "." || name == ".." { return String(localized: "Choose another name.", bundle: #bundle) }
        if name.contains("/") || name.contains("\0") {
            return String(localized: "A name can't contain “/”.", bundle: #bundle)
        }
        return nil
    }

    /// The copy's path, workspace-relative.
    public var destination: String { folder.isEmpty ? trimmedName : folder + "/" + trimmedName }

    /// Cancel is off while a save runs: it couldn't take the copy back.
    public var canCancel: Bool { phase != .saving }

    public var canSave: Bool {
        !trimmedName.isEmpty && nameProblem == nil && listingError == nil && !isLoading && phase != .saving
    }

    /// The root, then each folder down to `folder`.
    public var breadcrumbs: [Crumb] {
        var crumbs = [Crumb(name: String(localized: "Workspace", bundle: #bundle), path: "")]
        var path = ""
        for part in folder.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            crumbs.append(Crumb(name: String(part), path: path))
        }
        return crumbs
    }

    // MARK: Browsing

    /// Lists the source's own folder for a workspace file (the root when it is gone), else the root.
    public func load() async {
        guard !loaded else { return }
        loaded = true
        let start = FilePreviewPresentation.isWorkspacePath(sourcePath)
            ? sourcePath.split(separator: "/").dropLast().joined(separator: "/") : ""
        await go(to: start)
        if listingError != nil, !start.isEmpty { await go(to: "") }
    }

    public func open(_ child: String) async {
        await go(to: folder.isEmpty ? child : folder + "/" + child)
    }

    public func up() async {
        guard !folder.isEmpty else { return }
        await go(to: folder.split(separator: "/").dropLast().joined(separator: "/"))
    }

    public func go(to path: String) async {
        listing += 1
        let mine = listing
        folder = path
        folders = []
        listingError = nil
        isLoading = true
        let result: Result<FileListing, any Error>
        do { result = .success(try await list(path)) } catch { result = .failure(error) }
        guard mine == listing else { return }
        isLoading = false
        switch result {
        case .success(let listing):
            folders = listing.entries.filter { $0.kind == .dir }.map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        case .failure(let error):
            listingError = Self.text(for: error)
        }
    }

    // MARK: Saving

    /// Writes the copy: its path when written, nil when it wasn't (a taken name asks first: `confirmReplace`).
    public func submit() async -> String? {
        await write(replace: false)
    }

    /// Replaces the taken name.
    public func confirmReplace() async -> String? {
        guard phase == .confirmReplace else { return nil }
        return await write(replace: true)
    }

    public func cancelReplace() {
        if phase == .confirmReplace { phase = .editing }
    }

    private func write(replace: Bool) async -> String? {
        guard !trimmedName.isEmpty, nameProblem == nil, phase != .saving else { return nil }
        let path = destination
        phase = .saving
        do {
            try await save(path, replace)
            phase = .editing
            return path
        } catch let error as ProtocolError where error.code == .fileExists && !replace {
            phase = .confirmReplace
        } catch {
            phase = .failed(Self.text(for: error))
        }
        return nil
    }

    /// The daemon's own sentence (it names the path and the reason), else the generic wording.
    private static func text(for error: any Error) -> String {
        if let error = error as? ProtocolError, !error.message.isEmpty { return error.message }
        return ErrorMessage.text(for: error)
    }
}
