import Foundation
import PercolatorProtocol

/// How a project's work lands (ADR 0063): settings whose shared value is the target branch's `.percolator.json`, never the
/// project folder's. Precedence as everywhere: global, shared, then the person's `.percolator.local.json`.
struct LandingSettings: Sendable, Equatable {
    struct Command: Sendable, Equatable {
        /// Exactly what runs and what the person is shown.
        var text: String
        /// From the target branch: runs only once the person approved this very text (`MergeQueueStoredConsent`).
        var isShared: Bool
    }

    var verify: Command?
    var landed: Command?
    /// What the target branch says, applied or not.
    var shared = MergeQueueCommands()

    /// `files`: the target commit's, lowest first. `local`: the person's own, nil while its trust gate withholds it.
    init(global: MergeQueueConfig?, files: [MergeQueueConfig], local: MergeQueueConfig?) {
        func pick(_ key: KeyPath<MergeQueueConfig, String?>) -> (applies: Command?, shared: String?) {
            func text(_ config: MergeQueueConfig?) -> String? { config?[keyPath: key].flatMap(MergeQueueText.asShown) }
            let shared = files.compactMap { text($0) }.last
            let applies = text(local).map { Command(text: $0, isShared: false) } ?? shared.map { Command(text: $0, isShared: true) }
                ?? text(global).map { Command(text: $0, isShared: false) }
            return (applies, shared)
        }
        let (verify, landed) = (pick(\.verify), pick(\.landed))
        (self.verify, self.landed) = (verify.applies, landed.applies)
        shared = MergeQueueCommands(verify: verify.shared, landed: landed.shared)
    }

    /// The `mergeQueue` table of a file's text; nil when it can't be read. Only that table: another key's mistake is none here.
    static func table(of data: Data) -> MergeQueueConfig? {
        struct File: Decodable { var mergeQueue: MergeQueueConfig? }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        return (try? decoder.decode(File.self, from: data)).map { $0.mergeQueue ?? MergeQueueConfig() }
    }
}

extension ProjectConfigs {
    /// `files`: the `mergeQueue` tables of the target commit. The project folder's `.percolator.json`, and a local file that is
    /// the repository's (tracked, a link), have no say.
    func landing(for project: Project, files: [MergeQueueConfig]) async -> LandingSettings {
        let read = await layers(for: project)
        let isPersons = !read.localTracked && read.trust.local.honoured
        return LandingSettings(global: read.layers.global?.mergeQueue, files: files, local: isPersons ? read.layers.local?.mergeQueue : nil)
    }
}
