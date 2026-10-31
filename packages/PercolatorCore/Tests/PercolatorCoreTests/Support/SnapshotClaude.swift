import PercolatorProtocol

/// Claude's slice of the per-provider snapshot fields, for tests written against Claude alone.
extension Snapshot {
    var claudeModelCatalog: [ModelInfo] { modelCatalogs[.claude] ?? [] }
    var claudeSlashCommands: [String] { slashCommands[.claude] ?? [] }
}

/// Claude's slice of a project's per-provider slash commands.
extension Project {
    var claudeSlashCommands: [String]? { slashCommands?[.claude] }
}
