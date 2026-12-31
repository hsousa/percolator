import PercolatorProtocol

/// What a tool call is, whichever agent named it (#852): Claude's `Bash`/`Edit`, Codex's `exec_command`/`apply_patch` and
/// item types (`commandExecution`, `fileChange`). Names match ignoring case, `_` and `-`. One mapping for the summary
/// row, the spoken row and the groups (#580/#845); a name nobody knows is nil and keeps the generic tile.
enum ToolKind: Equatable, Sendable {
    case command, read, edit, multiEdit, write, grep, glob, webSearch, webFetch, applyPatch, fileChange, imageView, imageGeneration

    init?(name: String) {
        let key = String(name.lowercased().filter { $0 != "_" && $0 != "-" })
        switch key {
        case "bash", "exec", "execcommand", "shell", "commandexecution": self = .command
        case "read", "readfile": self = .read
        case "edit", "editfile", "strreplace", "strreplaceeditor": self = .edit
        case "multiedit": self = .multiEdit
        case "write", "writefile": self = .write
        case "grep": self = .grep
        case "glob": self = .glob
        case "websearch": self = .webSearch
        case "webfetch": self = .webFetch
        case "applypatch": self = .applyPatch
        case "filechange": self = .fileChange
        case "imageview": self = .imageView
        case _ where ToolUse.generatesImage(name: name): self = .imageGeneration
        default: return nil
        }
    }

    /// Edit, MultiEdit, Write and their spellings: calls whose input makes a diff (`EditDiff`).
    var makesDiff: Bool { self == .edit || self == .multiEdit || self == .write }
}

extension ToolRow {
    var kind: ToolKind? { ToolKind(name: name) }
}

/// Fields an agent may name differently on the same call.
enum ToolInput {
    /// The file a call works on: Claude's `file_path`, else `path`, `filePath`, `target_file`.
    static func path(_ input: JSONValue) -> String? {
        for key in ["file_path", "path", "filePath", "target_file"] {
            if let value = input[key]?.stringValue, !value.isEmpty { return value }
        }
        return nil
    }

    /// The command a call runs: `command` (Claude), else `cmd` (Codex's `exec_command`).
    static func command(_ input: JSONValue) -> String? {
        input["command"]?.stringValue ?? input["cmd"]?.stringValue
    }

    /// The files an `apply_patch` call touches, from its patch text's `*** Add|Update|Delete File:` headers.
    static func patchFiles(_ input: JSONValue) -> [String] {
        guard let patch = ["input", "patch", "command", "cmd"].lazy.compactMap({ input[$0]?.stringValue }).first else { return [] }
        let prefixes = ["*** Add File: ", "*** Update File: ", "*** Delete File: "]
        return patch.split(separator: "\n").compactMap { line in
            prefixes.first { line.hasPrefix($0) }.map { String(line.dropFirst($0.count)).trimmingCharacters(in: .whitespaces) }
        }
    }
}
