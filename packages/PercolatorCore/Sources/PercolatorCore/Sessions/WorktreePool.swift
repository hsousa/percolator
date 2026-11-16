import Foundation

/// One pooled worktree folder (`<worktrees dir>/<Project>/wt-NN`, #748, ADR 0015). Never moved or renamed.
struct WorktreePoolSlot: Codable, Sendable, Equatable {
    /// Canonical absolute path.
    var path: String
    /// When the slot was last released to the pool; nil while a session holds it.
    var releasedAt: Date?

    var isFree: Bool { releasedAt != nil }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

/// `<home>/projects/<id>/worktree-pool.json`. Decoding is tolerant: a malformed slot is dropped alone, a newer `version`
/// still yields the slots it can read, an unreadable file reads empty (startup reconcile re-adopts from `git worktree list`).
enum WorktreePoolFile {
    static let name = "worktree-pool.json"
    static let version = 1
    /// Larger files are left alone and read empty.
    static let maxBytes = 1 << 20

    private struct Document: Encodable {
        var version: Int
        var slots: [WorktreePoolSlot]
    }

    private struct Lenient: Decodable {
        var slots: [WorktreePoolSlot]

        enum CodingKeys: String, CodingKey { case slots }
        private struct Skip: Decodable {}

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var list = try container.nestedUnkeyedContainer(forKey: .slots)
            var slots: [WorktreePoolSlot] = []
            while !list.isAtEnd {
                if let slot = try? list.decode(WorktreePoolSlot.self), slot.path.hasPrefix("/") {
                    slots.append(slot)
                } else {
                    _ = try? list.decode(Skip.self)
                }
            }
            self.slots = slots
        }
    }

    static func url(in projectDirectory: URL) -> URL { projectDirectory.appending(path: name) }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static func load(_ url: URL) -> [WorktreePoolSlot] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.size] as? Int ?? 0) <= maxBytes,
              let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let document = try? decoder.decode(Lenient.self, from: data) else { return [] }
        // One entry per folder: the first wins.
        var seen = Set<String>()
        return document.slots.filter { seen.insert($0.path).inserted }
    }

    static func save(_ slots: [WorktreePoolSlot], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try encoder().encode(Document(version: version, slots: slots))
        try data.write(to: url, options: .atomic)
    }

    /// `wt-01`, `wt-02`, … (at least two digits).
    static func slotName(_ number: Int) -> String { String(format: "wt-%02d", number) }

    /// True for a folder name `slotName` makes.
    static func isSlotName(_ name: String) -> Bool {
        guard name.hasPrefix("wt-") else { return false }
        let digits = name.dropFirst(3)
        return digits.count >= 2 && digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber)
    }
}
