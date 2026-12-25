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
    /// Whether the project folder follows the target branch (#1605). It runs nothing, so no trust gate has a say.
    var updatesProjectFolder: Bool
    /// What the target branch says, applied or not.
    var shared = MergeQueueCommands()

    /// `files`: the target commit's, lowest first. `local`: the person's own; `trustsLocal` false: its gate withholds the commands.
    init(global: MergeQueueConfig?, files: [MergeQueueConfig], local: MergeQueueConfig?, trustsLocal: Bool = true) {
        func pick(_ key: KeyPath<MergeQueueConfig, String?>) -> (applies: Command?, shared: String?) {
            func text(_ config: MergeQueueConfig?) -> String? { config?[keyPath: key].flatMap(MergeQueueText.asShown) }
            let shared = files.compactMap { text($0) }.last
            let applies = text(trustsLocal ? local : nil).map { Command(text: $0, isShared: false) } ?? shared.map { Command(text: $0, isShared: true) }
                ?? text(global).map { Command(text: $0, isShared: false) }
            return (applies, shared)
        }
        let (verify, landed) = (pick(\.verify), pick(\.landed))
        (self.verify, self.landed) = (verify.applies, landed.applies)
        let updates = files.compactMap(\.updateProjectFolder).last
        updatesProjectFolder = local?.updateProjectFolder ?? updates ?? global?.updateProjectFolder ?? true
        shared = MergeQueueCommands(verify: verify.shared, landed: landed.shared, updatesProjectFolder: updates)
    }

    /// The `mergeQueue` table of a file's text; nil when it can't be read. Only that table: another key's mistake is none here.
    static func table(of data: Data) -> MergeQueueConfig? {
        /// A mistyped `updateProjectFolder` says nothing: it must not cost the commands beside it.
        struct Table: Decodable {
            let config: MergeQueueConfig
            init(from decoder: any Decoder) throws {
                let table = try decoder.container(keyedBy: MergeQueueConfig.CodingKeys.self)
                config = MergeQueueConfig(
                    verify: try table.decodeIfPresent(String.self, forKey: .verify), landed: try table.decodeIfPresent(String.self, forKey: .landed),
                    updateProjectFolder: (try? table.decodeIfPresent(Bool.self, forKey: .updateProjectFolder)) ?? nil)
            }
        }
        struct File: Decodable { var mergeQueue: Table? }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        return (try? decoder.decode(File.self, from: data)).map { $0.mergeQueue?.config ?? MergeQueueConfig() }
    }
}

extension ProjectConfigs {
    /// `files`: the `mergeQueue` tables of the target commit. The project folder's `.percolator.json`, and a local file that is
    /// the repository's (tracked, a link), have no say.
    func landing(for project: Project, files: [MergeQueueConfig]) async -> LandingSettings {
        let read = await layers(for: project)
        return LandingSettings(
            global: read.layers.global?.mergeQueue, files: files, local: read.localTracked ? nil : read.layers.local?.mergeQueue,
            trustsLocal: read.trust.local.honoured)
    }
}
