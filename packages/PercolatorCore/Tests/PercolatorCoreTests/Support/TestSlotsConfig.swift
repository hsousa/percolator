import Foundation

/// `config.json`'s pool budgets (`{"pools":{"xcode":{"budget":4}}}`), which `xcslot budget` writes: read back by tests,
/// and written by a fake budget setter.
enum TestSlotsConfig {
    static func budget(_ pool: String, in file: URL) -> Int? {
        pools(file)[pool]?["budget"] as? Int
    }

    static func set(_ pool: String, budget: Int, in file: URL) throws {
        var pools = pools(file)
        pools[pool] = ["budget": budget]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["pools": pools]).write(to: file, options: .atomic)
    }

    private static func pools(_ file: URL) -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object["pools"] as? [String: [String: Any]] ?? [:]
    }
}
