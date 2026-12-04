import Foundation
import OSLog
import PercolatorProtocol

/// What a `project.upserted` changed, for the persisted log (#1257): field names only, except `slashCommands`, logged as
/// per-provider counts (`slashCommands[claude] 120 -> 123`). Fields are read by reflection, so a new `Project` field is
/// covered without touching this; no value (name, path, hash) is ever logged.
enum ProjectUpsertLog {
    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "projects")

    static func log(from old: Project?, to new: Project) {
        let line = line(from: old, to: new)
        logger.notice("\(line, privacy: .public)")
    }

    /// `project.upserted h:p: slashCommands[claude] 120 -> 123, settings`; `added` for a new project.
    static func line(from old: Project?, to new: Project) -> String {
        guard let old else { return "project.upserted \(new.id): added" }
        let changed = changes(from: old, to: new)
        return "project.upserted \(new.id): \(changed.isEmpty ? "no field changed" : changed.joined(separator: ", "))"
    }

    static func changes(from old: Project, to new: Project) -> [String] {
        let before = Dictionary(fields(of: old), uniquingKeysWith: { first, _ in first })
        var changed: [String] = []
        for (name, value) in fields(of: new) where before[name] != value {
            if name == "slashCommands" {
                changed += slashCommandChanges(from: old.slashCommands, to: new.slashCommands)
            } else {
                changed.append(name)
            }
        }
        return changed
    }

    /// One entry per provider whose list changed: `slashCommands[claude] 120 -> 123` (`none` for no list).
    static func slashCommandChanges(from old: [ProviderID: [String]]?, to new: [ProviderID: [String]]?) -> [String] {
        let providers = Set((old ?? [:]).keys).union((new ?? [:]).keys).sorted()
        return providers.compactMap { provider in
            let before = old?[provider], after = new?[provider]
            guard before != after else { return nil }
            let from = before.map { "\($0.count)" } ?? "none", to = after.map { "\($0.count)" } ?? "none"
            return "slashCommands[\(provider.rawValue)] \(from) -> \(to)\(from == to ? " (names changed)" : "")"
        }
    }

    /// Each stored property's label and value; a value that isn't `Hashable` compares by its description.
    private static func fields(of project: Project) -> [(String, AnyHashable)] {
        Mirror(reflecting: project).children.compactMap { child in
            guard let label = child.label else { return nil }
            return (label, (child.value as? AnyHashable) ?? AnyHashable(String(describing: child.value)))
        }
    }
}
