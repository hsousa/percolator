import Foundation
import PercolatorProtocol

/// One pooled worktree folder (`<worktrees dir>/<Project>/ptr-NN`, #748, ADR 0015). Never moved or renamed.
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

    private static let slotPrefix = "ptr-"
    /// Slots made before `ptr-NN` keep their folder name: a move would cost their build caches and simulators.
    private static let legacySlotPrefix = "wt-"

    /// `ptr-01`, `ptr-02`, … (at least two digits).
    static func slotName(_ number: Int) -> String { slotPrefix + String(format: "%02d", number) }

    /// True for a folder name `slotName` makes, or made before (`wt-NN`).
    static func isSlotName(_ name: String) -> Bool {
        guard let prefix = [slotPrefix, legacySlotPrefix].first(where: name.hasPrefix) else { return false }
        let digits = name.dropFirst(prefix.count)
        return digits.count >= 2 && digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber)
    }
}

/// What `project.updateSetting` accepts for the pool's keys (#750); `ResolvedWorktreeReuse` still clamps hand edits.
enum WorktreePoolLimits {
    static let maxFree = WorktreePoolRules.maxFreeRange.upperBound
    static let maxIdleDays = WorktreePoolRules.idleDaysRange.upperBound
    static let maxWipe = WorktreePoolRules.maxWipe
    static let maxWipeBytes = WorktreePoolRules.maxWipeBytes

    /// The value for `key` (a pool key), or `invalidRequest`.
    static func validated(_ value: ProjectSettingValue, key: ProjectSettingKey) throws -> ProjectSettingValue {
        func refuse(_ message: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: message) }
        switch key {
        case .reuseWorktrees:
            guard value.boolValue != nil else { throw refuse("\(key.rawValue) is true or false") }
        case .poolMaxFree:
            guard let count = value.intValue, WorktreePoolRules.maxFreeRange.contains(count) else {
                throw refuse("\(key.rawValue) is a whole number from 0 to \(maxFree)")
            }
        case .poolIdleDays:
            guard let days = value.intValue, WorktreePoolRules.idleDaysRange.contains(days) else {
                throw refuse("\(key.rawValue) is a whole number of days from 1 to \(maxIdleDays)")
            }
        case .poolWipe:
            guard let globs = value.stringsValue else { throw refuse("\(key.rawValue) is a list of patterns") }
            guard globs.count <= maxWipe else { throw refuse("\(key.rawValue) holds at most \(maxWipe) patterns") }
            for glob in globs {
                guard !glob.trimmingCharacters(in: .whitespaces).isEmpty, glob.utf8.count <= maxWipeBytes,
                      !glob.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw refuse("A wipe pattern is non-blank, at most \(maxWipeBytes) bytes, without control characters")
                }
            }
        default:
            throw refuse("\(key.rawValue) isn't a worktree pool setting")
        }
        return value
    }

    /// The edits writing `value` (nil: removal) at `keyPath` (`worktrees.reuse.<field>`) into a config file holding
    /// `text`. `worktrees.reuse` may be a bool (= `enabled`) the editor can't descend into: a field write turns it into a
    /// table keeping the flag, `enabled` replaces it, removing `enabled` removes it, removing another field does nothing.
    static func edits(
        keyPath: [String], value: ConfigFileEditor.JSONValue?, in text: String
    ) -> [(keyPath: [String], value: ConfigFileEditor.JSONValue?)] {
        guard let field = keyPath.last, let flag = reuseFlag(in: text) else { return [(keyPath, value)] }
        let reuse = Array(keyPath.dropLast())
        switch (value, field == "enabled") {
        case (nil, true): return [(reuse, nil)]
        case (nil, false): return []
        case (let value?, true): return [(reuse, .object([("enabled", value)]))]
        case (let value?, false): return [(reuse, .object([("enabled", .bool(flag)), (field, value)]))]
        }
    }

    /// `worktrees.reuse` when the text holds it as a JSON bool; nil otherwise (a table, absent, or text that doesn't
    /// parse, which the editor then refuses).
    private static func reuseFlag(in text: String) -> Bool? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed) as? [String: Any],
              let number = (object["worktrees"] as? [String: Any])?["reuse"] as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
