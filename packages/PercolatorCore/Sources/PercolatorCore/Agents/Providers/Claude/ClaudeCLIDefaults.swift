import Foundation

/// Where Claude's CLI keeps the user settings that decide what it applies with no flag (#668): `$CLAUDE_CONFIG_DIR` or
/// `~/.claude`. The daemon never parses it (the CLI resolves more than the file says: `effortLevel` isn't what it
/// applies); an edit only re-runs the catalog probe, whose `get_settings` answer is the CLI default.
enum ClaudeCLIDefaults {
    static func configDirectory(environment: [String: String]) -> URL {
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty { return URL(fileURLWithPath: dir, isDirectory: true) }
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: ".claude", directoryHint: .isDirectory)
    }

    static func settingsFile(environment: [String: String]) -> URL {
        configDirectory(environment: environment).appending(path: "settings.json", directoryHint: .notDirectory)
    }
}
