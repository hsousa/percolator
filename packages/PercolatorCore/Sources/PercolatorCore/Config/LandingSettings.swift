import Foundation
import PercolatorProtocol

/// The landing tables of one config file.
struct LandingFile: Sendable, Equatable {
    var mergeQueue: MergeQueueConfig?
    var landing: LandingConfig?
}

/// How a project's work lands (ADR 0063, 0065): settings whose shared value is the target branch's `.percolator.json`, never the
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
    /// Nil: nobody said, so the first landing asks (ADR 0065).
    var method: LandingMethod?
    /// Agents land finished work without being asked. Never from the target branch alone: the person's own, or their global one.
    var landsWhenFinished: Bool
    /// What the target branch says, applied or not.
    var shared = MergeQueueCommands()

    /// Whether the merge queue may take this project's work, as far as the settings go.
    var allowsQueue: Bool { method == nil || method == .queue }

    /// `files`: the target commit's, lowest first. `local`: the person's own; `trustsLocal` false: its gate withholds all of it
    /// but `updateProjectFolder`.
    init(global: LandingFile, files: [LandingFile], local: LandingFile, trustsLocal: Bool = true) {
        func pick(_ key: KeyPath<MergeQueueConfig, String?>) -> (applies: Command?, shared: String?) {
            func text(_ file: LandingFile?) -> String? { file?.mergeQueue?[keyPath: key].flatMap(MergeQueueText.asShown) }
            let shared = files.compactMap { text($0) }.last
            let applies = text(trustsLocal ? local : nil).map { Command(text: $0, isShared: false) } ?? shared.map { Command(text: $0, isShared: true) }
                ?? text(global).map { Command(text: $0, isShared: false) }
            return (applies, shared)
        }
        let (verify, landed) = (pick(\.verify), pick(\.landed))
        (self.verify, self.landed) = (verify.applies, landed.applies)
        let updates = files.compactMap(\.mergeQueue?.updateProjectFolder).last
        updatesProjectFolder = local.mergeQueue?.updateProjectFolder ?? updates ?? global.mergeQueue?.updateProjectFolder ?? true

        func method(_ file: LandingFile) -> LandingMethod? { file.landing?.method.flatMap(LandingMethod.init(setting:)) }
        func moment(_ file: LandingFile) -> LandingMoment? { file.landing?.when.flatMap(LandingMoment.init(setting:)) }
        let own = trustsLocal ? local : LandingFile()
        let (sharedMethod, sharedMoment) = (files.compactMap(method).last, files.compactMap(moment).last)
        self.method = method(own) ?? sharedMethod ?? method(global)
        landsWhenFinished = (moment(own) ?? (sharedMoment == .asked ? .asked : nil) ?? moment(global)) == .finished
        shared = MergeQueueCommands(
            verify: verify.shared, landed: landed.shared, updatesProjectFolder: updates, method: sharedMethod?.rawValue, when: sharedMoment?.rawValue)
    }

    /// The landing tables of a file's text; nil when it can't be read. Only those: another key's mistake is none here.
    static func file(of data: Data) -> LandingFile? {
        /// A mistyped `updateProjectFolder` says nothing: it must not cost the commands beside it.
        struct Queue: Decodable {
            let config: MergeQueueConfig
            init(from decoder: any Decoder) throws {
                let table = try decoder.container(keyedBy: MergeQueueConfig.CodingKeys.self)
                config = MergeQueueConfig(
                    verify: try table.decodeIfPresent(String.self, forKey: .verify), landed: try table.decodeIfPresent(String.self, forKey: .landed),
                    updateProjectFolder: (try? table.decodeIfPresent(Bool.self, forKey: .updateProjectFolder)) ?? nil)
            }
        }
        /// Something other than text is a value nobody knows: it reads as one, so nothing is pushed on its account.
        struct Landing: Decodable {
            let config: LandingConfig
            init(from decoder: any Decoder) throws {
                let table = try decoder.container(keyedBy: LandingConfig.CodingKeys.self)
                func text(_ key: LandingConfig.CodingKeys) -> String? {
                    guard table.contains(key), (try? table.decodeNil(forKey: key)) != true else { return nil }
                    return (try? table.decode(String.self, forKey: key)) ?? "unreadable"
                }
                config = LandingConfig(method: text(.method), when: text(.when))
            }
        }
        struct File: Decodable {
            var mergeQueue: MergeQueueConfig?
            var landing: LandingConfig?
            enum CodingKeys: CodingKey { case mergeQueue, landing }

            /// Each on its own: a mistake in one table must not cost the other, or work would be pushed where the file says not to.
            init(from decoder: any Decoder) throws {
                let file = try decoder.container(keyedBy: CodingKeys.self)
                mergeQueue = (try? file.decodeIfPresent(Queue.self, forKey: .mergeQueue))??.config
                guard file.contains(.landing), (try? file.decodeNil(forKey: .landing)) != true else { return }
                landing = (try? file.decode(Landing.self, forKey: .landing))?.config ?? LandingConfig(method: "unreadable")
            }
        }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        return (try? decoder.decode(File.self, from: data)).map { LandingFile(mergeQueue: $0.mergeQueue, landing: $0.landing) }
    }
}

extension ProjectConfigs {
    /// `files`: the landing tables of the target commit. The project folder's `.percolator.json`, and a local file that is the
    /// repository's (tracked, a link), have no say.
    func landing(for project: Project, files: [LandingFile]) async -> LandingSettings {
        let read = await layers(for: project)
        func file(_ config: PercolatorConfig?) -> LandingFile { LandingFile(mergeQueue: config?.mergeQueue, landing: config?.landing) }
        return LandingSettings(
            global: file(read.layers.global), files: files, local: read.localTracked ? LandingFile() : file(read.layers.local),
            trustsLocal: read.trust.local.honoured)
    }
}
