import Foundation
import PercolatorClient
import PercolatorProtocol

/// The trust review's wording (#744): what a repo asks to run (`.percolator.json` commands) and which Claude project files
/// it commits (`TrustItem.isClaudeFile`) are different asks, so the title, intro and button name what is reviewed. Pure.
public enum TrustReviewText {
    public enum Subject: Equatable, Sendable { case commands, files, both }

    public static func subject(of items: [TrustItem]) -> Subject {
        let files = items.contains(where: \.isClaudeFile)
        let commands = items.contains { !$0.isClaudeFile }
        return switch (commands, files) {
        case (true, true): .both
        case (false, true): .files
        default: .commands
        }
    }

    private static var claude: String { ProviderDisplay.claudeName }

    public static func title(_ subject: Subject) -> String {
        switch subject {
        case .commands: String(localized: "Run this repo's commands?", bundle: #bundle)
        case .files: String(localized: "Use this repo's \(claude) settings?", bundle: #bundle)
        case .both: String(localized: "Trust this repo's commands and \(claude) settings?", bundle: #bundle)
        }
    }

    public static func approveButton(_ subject: Subject) -> String {
        switch subject {
        case .commands: String(localized: "Trust These Commands", bundle: #bundle)
        case .files: String(localized: "Trust These Files", bundle: #bundle)
        case .both: String(localized: "Trust Repo", bundle: #bundle)
        }
    }

    public static func intro(_ subject: Subject, state: TrustState) -> String {
        let changed = state == .changed
        return switch (subject, changed) {
        case (.commands, true):
            String(localized: "These commands changed since you approved them. Percolator ignores them until you review them again.", bundle: #bundle)
        case (.commands, false):
            String(localized: "This repo asks Percolator to run the following. Percolator ignores them until you approve.", bundle: #bundle)
        case (.files, true):
            // One localized literal: a split key would change the string catalog entry.
            // swiftlint:disable:next line_length
            String(localized: "This repo's \(claude) settings changed since you approved them. Until you review them again, \(claude) Code runs without the project's settings, CLAUDE.md and slash commands.", bundle: #bundle)
        case (.files, false):
            // One localized literal: a split key would change the string catalog entry.
            // swiftlint:disable:next line_length
            String(localized: "This repo commits \(claude) Code settings that run on their own. Until you approve, \(claude) Code runs without the project's settings, CLAUDE.md and slash commands.", bundle: #bundle)
        case (.both, true):
            String(localized: "What this repo asks for changed since you approved it. Percolator ignores it until you review it again.", bundle: #bundle)
        case (.both, false):
            String(localized: "This repo asks Percolator to run commands and commits \(claude) Code settings. Percolator ignores them until you approve.", bundle: #bundle)
        }
    }

    /// The one-line notice above a session (#1271): what is ignored and what that costs. A session's status judges its own
    /// workspace's Claude files, so the files' cost (no project settings, CLAUDE.md or slash commands for Claude Code) is
    /// named whenever they are part of what waits for review.
    public static func banner(_ status: ProjectTrustStatus) -> String {
        let subject = subject(of: status.items)
        let changed = status.state == .changed
        let count = status.items.count { !$0.isClaudeFile }
        switch subject {
        case .commands:
            if changed {
                return String(localized: "This repo's commands changed since you approved them. They are ignored until you review them again.", bundle: #bundle)
            }
            return count == 1
                ? String(localized: "This repo wants to run 1 command. It is ignored until you approve it.", bundle: #bundle)
                : String(localized: "This repo wants to run \(count) commands. They are ignored until you approve them.", bundle: #bundle)
        case .files, .both:
            return changed
                // One localized literal: a split key would change the string catalog entry.
                // swiftlint:disable:next line_length
                ? String(localized: "This checkout's \(claude) settings changed since you approved them. \(claude) Code runs without the project's settings, CLAUDE.md and slash commands until you review them.", bundle: #bundle)
                : String(localized: "\(claude) Code runs without this checkout's project settings, CLAUDE.md and slash commands until you approve its \(claude) settings.", bundle: #bundle)
        }
    }

    public static func staleNote(_ subject: Subject) -> String {
        switch subject {
        case .commands: String(localized: "The commands changed while you were reviewing them. Review them again.", bundle: #bundle)
        case .files, .both: String(localized: "The repo changed while you were reviewing it. Review it again.", bundle: #bundle)
        }
    }

    public static func commandsHeader() -> String { String(localized: "Commands", bundle: #bundle) }

    public static func filesHeader() -> String { String(localized: "\(claude) files", bundle: #bundle) }

    // MARK: Claude file rows

    /// The row title: what the file is, not its path.
    public static func fileName(_ file: String) -> String {
        switch file {
        case ".claude/settings.json": String(localized: "\(claude) settings", bundle: #bundle)
        case ".mcp.json": String(localized: "MCP servers", bundle: #bundle)
        default: file
        }
    }

    /// What the file controls when approved.
    public static func fileControls(_ file: String) -> String {
        switch file {
        case ".claude/settings.json":
            String(localized: "Hooks that run shell commands, permissions and environment variables for \(claude) Code in this repo.", bundle: #bundle)
        case ".mcp.json":
            String(localized: "MCP servers \(claude) Code starts and connects to in this repo.", bundle: #bundle)
        default: ""
        }
    }

    /// What declining a file means (the same for both files).
    public static func notNow() -> String {
        String(localized: "Not Now: \(claude) Code runs without this file's settings.", bundle: #bundle)
    }

    /// Secondary detail: the hash prefix and size of a hashed item, nil otherwise.
    public static func fingerprint(_ item: TrustItem) -> String? {
        guard let hash = item.contentHash else { return nil }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(hash.bytes), countStyle: .file)
        return String(localized: "SHA-256 \(String(hash.hex.prefix(12))) · \(formatted)", bundle: #bundle)
    }

    /// Why a Claude file item can't be approved (its value isn't a hash); nil when it can.
    public static func unapprovable(_ item: TrustItem) -> String? {
        guard item.isClaudeFile, !item.value.hasPrefix(TrustItem.hashPrefix) else { return nil }
        let reason = switch item.value {
        case TrustItem.notRegularFile:
            String(localized: "It's a symbolic link or not a regular file, so Percolator never reads it.", bundle: #bundle)
        case TrustItem.tooLargeFile:
            String(localized: "It's larger than \(limit), so Percolator doesn't read it.", bundle: #bundle)
        default:
            String(localized: "Percolator can't read it.", bundle: #bundle)
        }
        return reason + " " + String(localized: "It can't be approved: \(claude) Code always runs without it.", bundle: #bundle)
    }

    /// The button that opens a file's body. Neutral: whether a diff exists is known only once it's read.
    public static func showButton() -> String { String(localized: "Show File", bundle: #bundle) }

    private static var limit: String {
        ByteCountFormatter.string(fromByteCount: Int64(TrustItem.claudeFileSizeLimit), countStyle: .file)
    }

    public static func hideButton() -> String { String(localized: "Hide", bundle: #bundle) }
}
