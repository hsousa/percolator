import Foundation
import PercolatorProtocol

/// A copy of each window's `ClientSceneState` in `<home>/windows.json`, written as it changes. `@SceneStorage` is only
/// flushed by a normal quit, so after a force-kill or a crash a window would come back empty; this copy is what it
/// restores from then. Each window has an app-assigned id (kept in its `@SceneStorage` too: a normal relaunch matches
/// windows by it, exactly as before).
///
/// After a force-kill no window knows its id, so for a short time after launch (`claimWindow`) a window without a
/// stored id claims the oldest entry nobody has claimed yet. Entries still unclaimed when that time ends are stale
/// (their window did not come back) and are dropped, and so is the entry of a window the person closes.
@MainActor
final class WindowStateStore {
    struct Entry: Codable, Equatable {
        var id: UUID
        var state: String
        var updated: Date
    }

    private struct File: Codable {
        var version = 1
        var windows: [Entry] = []
    }

    /// What a window starts from: its id and the state to restore ("" when there is none).
    struct Resolved: Equatable {
        var id: UUID
        var state: String
    }

    static let maxEntries = 32
    static let maxAge: TimeInterval = 30 * 24 * 3600

    private let file: URL
    private let now: @Sendable () -> Date
    private var entries: [Entry]
    private var claimed: Set<UUID> = []
    private(set) var isClaiming = true
    private var settleTask: Task<Void, Never>?
    /// False after the file was newer than this version or unreadable: nothing is written over it.
    private var writable = true

    init(file: URL, claimWindow: Duration = .seconds(15), now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.now = now
        entries = []
        load()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: claimWindow)
            guard !Task.isCancelled else { return }
            self?.endClaiming()
        }
    }

    deinit { settleTask?.cancel() }

    var ids: [UUID] { entries.map(\.id) }

    func state(for id: UUID) -> String? { entries.first { $0.id == id }?.state }

    /// The id and state a window starts from. A window with a stored id keeps it (and its `@SceneStorage` state, or the
    /// copy when that is empty: a crash left the id but not the state); one without claims an unclaimed entry while
    /// claiming is open, else gets a new id and nothing to restore.
    func resolve(storedID: String, storedState: String) -> Resolved {
        if let id = UUID(uuidString: storedID), !claimed.contains(id) {
            claimed.insert(id)
            return Resolved(id: id, state: storedState.isEmpty ? (state(for: id) ?? "") : storedState)
        }
        if isClaiming, storedID.isEmpty || UUID(uuidString: storedID) == nil,
           let entry = entries.first(where: { !claimed.contains($0.id) }) {
            claimed.insert(entry.id)
            return Resolved(id: entry.id, state: storedState.isEmpty ? entry.state : storedState)
        }
        let id = UUID()
        claimed.insert(id)
        return Resolved(id: id, state: storedState)
    }

    func save(_ state: String, for id: UUID) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            guard entries[index].state != state else { return }
            entries[index].state = state
            entries[index].updated = now()
        } else {
            entries.append(Entry(id: id, state: state, updated: now()))
        }
        persist()
    }

    /// The person closed the window: its copy goes.
    func remove(_ id: UUID) {
        claimed.remove(id)
        guard entries.contains(where: { $0.id == id }) else { return }
        entries.removeAll { $0.id == id }
        persist()
    }

    /// Closes the claim period now and drops the entries nobody claimed.
    func endClaiming() {
        isClaiming = false
        settleTask?.cancel()
        let before = entries.count
        entries.removeAll { !claimed.contains($0.id) }
        if entries.count != before { persist() }
    }

    // MARK: File

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        guard let decoded = try? PercolatorJSON.decoder().decode(File.self, from: data), decoded.version <= 1 else {
            writable = false
            return
        }
        let cutoff = now().addingTimeInterval(-Self.maxAge)
        entries = decoded.windows
            .filter { $0.updated >= cutoff }
            .sorted { $0.updated < $1.updated }
            .suffix(Self.maxEntries)
            .map { $0 }
    }

    private func persist() {
        guard writable else { return }
        let signpost = Perf.client.beginInterval(Perf.Name.sceneStatePersist, id: Perf.client.makeSignpostID())
        defer { Perf.client.endInterval(Perf.Name.sceneStatePersist, signpost) }
        if entries.count > Self.maxEntries { entries = Array(entries.suffix(Self.maxEntries)) }
        guard let data = try? PercolatorJSON.encoder().encode(File(windows: entries)) else { return }
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
