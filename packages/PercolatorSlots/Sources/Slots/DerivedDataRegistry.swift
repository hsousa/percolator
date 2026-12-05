import Foundation

/// `<root>/derived-data.json` (#1221): the DerivedData folder each queued `xcodebuild` built in, with the checkout it ran
/// for, so `derived-data delete --gone` reclaims it once that checkout is deleted. Mutations run under
/// `<root>/.derived-data.lock`; writes are atomic. A corrupt file reads as empty (bad entries dropped, good ones kept).
public struct DerivedDataRegistry: Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        /// The DerivedData folder (absolute).
        public var folder: String
        /// The checkout the build ran for (canonical).
        public var checkout: String
        public var recordedAt: Date

        public init(folder: String, checkout: String, recordedAt: Date) {
            self.folder = folder
            self.checkout = checkout
            self.recordedAt = recordedAt
        }
    }

    public let root: URL

    public init(root: URL) { self.root = root }

    var file: URL { root.appending(path: "derived-data.json") }
    var lockPath: String { root.appending(path: ".derived-data.lock").path }

    /// Records `folder` for `checkout`, replacing its entry. Always written (a fresh `recordedAt`): a sweep that read the
    /// old entry removes only that one (`remove`), never this run's.
    public func record(folder: String, checkout: String, now: Date = Date()) throws {
        guard !folder.isEmpty, !checkout.isEmpty else { return }
        try mutate { entries in
            entries.removeAll { $0.folder == folder }
            entries.append(Entry(folder: folder, checkout: checkout, recordedAt: now))
        }
    }

    /// Removes the entries still exactly as given (one recorded again since stays).
    public func remove(_ stale: [Entry]) throws {
        guard !stale.isEmpty else { return }
        try mutate { $0.removeAll { stale.contains($0) } }
    }

    public func entries() -> [Entry] { read() }

    private func mutate(_ change: (inout [Entry]) -> Void) throws {
        try StoreFiles.createDirectory(root)
        try FileLock.withLock(at: lockPath) {
            // A temp file being written is flocked (`writeLocked`): only a crashed writer's leftovers go.
            try StoreFiles.sweepTemps(in: root)
            var entries = read()
            change(&entries)
            try StoreFiles.writeAtomically(try StoreCoding.encoder().encode(entries), to: file)
        }
    }

    private func read() -> [Entry] {
        guard let data = StoreFiles.read(file, limit: StoreFiles.maxSimsBytes),
              let lossy = try? StoreCoding.decoder().decode([Lossy].self, from: data) else { return [] }
        return lossy.compactMap(\.entry)
    }

    private struct Lossy: Decodable {
        let entry: Entry?
        init(from decoder: any Decoder) throws { entry = try? Entry(from: decoder) }
    }
}
