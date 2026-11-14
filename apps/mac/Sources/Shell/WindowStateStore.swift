import Foundation
import PercolatorClient
import PercolatorProtocol

/// A copy of each window's `ClientSceneState` in `<home>/windows.json`, written as it changes. `@SceneStorage` is only
/// flushed by a normal quit, so after a force-kill or a crash a window would come back empty; this copy is what it
/// restores from then. Each window has an app-assigned id (kept in its `@SceneStorage` too: a normal relaunch matches
/// windows by it, exactly as before).
///
/// After a force-kill no window knows its id, so for a short time after launch (`claimWindow`) a window without a
/// stored id claims the oldest entry nobody has claimed yet. Entries still unclaimed when that time ends are stale
/// (their window did not come back) and are dropped, and so is the entry of a window the person closes.
///
/// Writes (#631): a change only records the value and (re)starts a `debounce` timer; when it fires, a snapshot goes to
/// `WindowStateWriter`, which encodes and writes on its own serial queue and hands each window's encoded string back
/// (its `@SceneStorage`). The main thread never encodes or touches the file on a change. `flush()` (resign active)
/// writes at once in the background; `flushNow()` (terminate) waits for it, behind any write still queued.
@MainActor
final class WindowStateStore {
    struct Entry: Codable, Equatable, Sendable {
        var id: UUID
        var state: String
        var updated: Date
    }

    fileprivate struct File: Codable {
        var version = 1
        var windows: [Entry] = []
    }

    /// What a window starts from: its id and the state to restore ("" when there is none).
    struct Resolved: Equatable {
        var id: UUID
        var state: String
    }

    /// One window as held here: the live value once saved this run, the encoded string once known (loaded, or handed
    /// back by a write of exactly `value`).
    fileprivate struct Window: Sendable {
        var id: UUID
        var value: ClientSceneState?
        var encoded: String?
        var updated: Date
    }

    static let maxEntries = 32
    static let maxAge: TimeInterval = 30 * 24 * 3600
    static let debounce: Duration = .milliseconds(500)

    private let writer: WindowStateWriter
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private var windows: [Window]
    private var claimed: Set<UUID> = []
    private(set) var isClaiming = true
    private var settleTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    /// What gets each window's encoded string after a write (its `@SceneStorage`).
    private var stored: [UUID: @MainActor (String) -> Void] = [:]
    /// A change not yet handed to the writer.
    private(set) var hasPendingWrite = false
    /// Each write's number; a write's strings are delivered only when no newer write's were.
    private var generation = 0
    private var delivered = 0
    /// False after the file was newer than this version or unreadable: nothing is written over it.
    private var writable = true

    init(
        file: URL, claimWindow: Duration = .seconds(15), clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() },
        write: @escaping WindowStateWriter.Write = WindowStateWriter.atomicWrite
    ) {
        writer = WindowStateWriter(file: file, write: write)
        self.clock = clock
        self.now = now
        windows = []
        load(file)
        settleTask = Task { [weak self, clock] in
            do { try await clock.sleep(for: claimWindow) } catch { return }
            guard !Task.isCancelled else { return }
            self?.endClaiming()
        }
    }

    deinit {
        settleTask?.cancel()
        debounceTask?.cancel()
    }

    var ids: [UUID] { windows.map(\.id) }

    func state(for id: UUID) -> String? {
        guard let window = windows.first(where: { $0.id == id }) else { return nil }
        return window.encoded ?? window.value?.encoded()
    }

    /// The id and state a window starts from. A window with a stored id keeps it, with the copy's state: `@SceneStorage`
    /// gets each string only after its write, and a quit flushes the copy last, so the copy is never older; its
    /// `@SceneStorage` state only when there is no copy. One without claims an unclaimed entry while claiming is open,
    /// else gets a new id and nothing to restore.
    func resolve(storedID: String, storedState: String) -> Resolved {
        if let id = UUID(uuidString: storedID), !claimed.contains(id) {
            claimed.insert(id)
            return Resolved(id: id, state: state(for: id) ?? storedState)
        }
        if isClaiming, storedID.isEmpty || UUID(uuidString: storedID) == nil,
           let window = windows.first(where: { !claimed.contains($0.id) }) {
            claimed.insert(window.id)
            return Resolved(id: window.id, state: storedState.isEmpty ? (state(for: window.id) ?? "") : storedState)
        }
        let id = UUID()
        claimed.insert(id)
        return Resolved(id: id, state: storedState)
    }

    /// Records the window's state (an equal one changes nothing) and schedules the write; `stored` gets the encoded
    /// string once a write has it.
    func save(_ state: ClientSceneState, for id: UUID, stored: (@MainActor (String) -> Void)? = nil) {
        if let stored { self.stored[id] = stored }
        if let index = windows.firstIndex(where: { $0.id == id }) {
            guard windows[index].value != state else { return }
            windows[index].value = state
            windows[index].encoded = nil
            windows[index].updated = now()
        } else {
            windows.append(Window(id: id, value: state, encoded: nil, updated: now()))
        }
        changed()
    }

    /// The person closed the window: its copy goes.
    func remove(_ id: UUID) {
        claimed.remove(id)
        stored[id] = nil
        guard windows.contains(where: { $0.id == id }) else { return }
        windows.removeAll { $0.id == id }
        changed()
    }

    /// Closes the claim period now and drops the entries nobody claimed.
    func endClaiming() {
        isClaiming = false
        settleTask?.cancel()
        let before = windows.count
        windows.removeAll { !claimed.contains($0.id) }
        if windows.count != before { changed() }
    }

    /// Hands a pending change to the writer now (the app resigns active); the write runs in the background.
    func flush() {
        guard let write = takeWrite() else { return }
        let generation = write.generation
        writer.write(write.snapshot) { [weak self] strings in
            MainActor.assumeIsolated { self?.deliver(strings, generation: generation) }
        }
    }

    /// Writes a pending change before returning, after any write already queued (the app terminates).
    func flushNow() {
        guard let write = takeWrite() else {
            writer.drain()
            return
        }
        deliver(writer.writeAndWait(write.snapshot), generation: write.generation)
    }

    // MARK: Writing

    private func changed() {
        hasPendingWrite = true
        debounceTask?.cancel()
        debounceTask = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.debounce) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func takeWrite() -> (snapshot: WindowStateWriter.Snapshot, generation: Int)? {
        debounceTask?.cancel()
        debounceTask = nil
        guard hasPendingWrite else { return nil }
        hasPendingWrite = false
        if windows.count > Self.maxEntries {
            windows = Array(windows.suffix(Self.maxEntries))
            let kept = Set(windows.map(\.id))
            stored = stored.filter { kept.contains($0.key) }
        }
        generation += 1
        let wanted = Set(stored.keys)
        let snapshot = WindowStateWriter.Snapshot(
            windows: windows.map { window in
                .init(id: window.id, value: window.value, encoded: window.encoded, updated: window.updated,
                      delivers: wanted.contains(window.id) && window.encoded == nil)
            },
            writesFile: writable
        )
        return (snapshot, generation)
    }

    /// The strings a write encoded: kept (while the window still holds that value) and handed to `@SceneStorage`,
    /// unless a newer write's were already delivered.
    private func deliver(_ strings: [UUID: WindowStateWriter.Encoded], generation: Int) {
        guard generation > delivered else { return }
        delivered = generation
        for (id, encoded) in strings {
            guard let index = windows.firstIndex(where: { $0.id == id }), windows[index].value == encoded.value else {
                continue
            }
            windows[index].encoded = encoded.string
            stored[id]?(encoded.string)
        }
    }

    // MARK: File

    private func load(_ file: URL) {
        guard let data = try? Data(contentsOf: file) else { return }
        guard let decoded = try? PercolatorJSON.decoder().decode(File.self, from: data), decoded.version <= 1 else {
            writable = false
            return
        }
        let cutoff = now().addingTimeInterval(-Self.maxAge)
        windows = decoded.windows
            .filter { $0.updated >= cutoff }
            .sorted { $0.updated < $1.updated }
            .suffix(Self.maxEntries)
            // Decoded once at launch so a window restoring it unchanged saves nothing.
            .map { Window(id: $0.id, value: ClientSceneState(encoded: $0.state), encoded: $0.state, updated: $0.updated) }
    }
}

/// Encodes and writes `WindowStateStore` snapshots on one serial queue, in the order they were handed over.
final class WindowStateWriter: Sendable {
    struct Snapshot: Sendable {
        struct Window: Sendable {
            var id: UUID
            var value: ClientSceneState?
            var encoded: String?
            var updated: Date
            /// Hand this window's encoded string back (it has a `@SceneStorage` and a new value).
            var delivers: Bool
        }

        var windows: [Window]
        var writesFile: Bool
    }

    struct Encoded: Sendable {
        var value: ClientSceneState?
        var string: String
    }

    typealias Write = @Sendable (Data, URL) throws -> Void

    /// The real write: the folder, then the file atomically.
    static let atomicWrite: Write = { data, file in
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    private let file: URL
    private let writeFile: Write
    private let queue = DispatchQueue(label: "dev.percolator.window-state", qos: .utility)

    init(file: URL, write: @escaping Write = atomicWrite) {
        self.file = file
        writeFile = write
    }

    /// Encodes and writes in the background; `done` runs on the main queue with the strings to hand back.
    func write(_ snapshot: Snapshot, done: @escaping @Sendable ([UUID: Encoded]) -> Void) {
        queue.async { [self] in
            dispatchPrecondition(condition: .notOnQueue(.main))
            let strings = perform(snapshot)
            DispatchQueue.main.async { done(strings) }
        }
    }

    /// Encodes and writes before returning, after every write already queued.
    func writeAndWait(_ snapshot: Snapshot) -> [UUID: Encoded] {
        queue.sync { perform(snapshot) }
    }

    /// Returns once every write already queued is done.
    func drain() {
        queue.sync {}
    }

    private func perform(_ snapshot: Snapshot) -> [UUID: Encoded] {
        let signpost = Perf.client.beginInterval(Perf.Name.sceneStatePersist, id: Perf.client.makeSignpostID())
        defer { Perf.client.endInterval(Perf.Name.sceneStatePersist, signpost) }
        var strings: [UUID: Encoded] = [:]
        var entries: [WindowStateStore.Entry] = []
        for window in snapshot.windows {
            let string = window.encoded ?? window.value?.encoded() ?? ""
            if window.delivers { strings[window.id] = Encoded(value: window.value, string: string) }
            entries.append(.init(id: window.id, state: string, updated: window.updated))
        }
        guard snapshot.writesFile,
              let data = try? PercolatorJSON.encoder().encode(WindowStateStore.File(windows: entries)) else { return strings }
        do {
            try writeFile(data, file)
        } catch {
            // `resolve` prefers the copy over `@SceneStorage` (which still gets the strings): a copy that could not be
            // updated must not outlive the newer state.
            try? FileManager.default.removeItem(at: file)
        }
        return strings
    }
}
