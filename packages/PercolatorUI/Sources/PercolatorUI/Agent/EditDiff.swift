import PercolatorProtocol

public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case context, added, removed }
    public let kind: Kind
    public let text: String
    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Line diffs for Edit/Write/MultiEdit tool calls, computed from the tool input (not from git).
public enum EditDiff {
    public static func lines(old: String, new: String) -> [DiffLine] {
        let before = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let after = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result: [DiffLine] = []
        var i = 0, j = 0
        while i < before.count || j < after.count {
            if i < before.count, removed.contains(i) {
                result.append(DiffLine(kind: .removed, text: before[i])); i += 1
            } else if j < after.count, inserted.contains(j) {
                result.append(DiffLine(kind: .added, text: after[j])); j += 1
            } else {
                result.append(DiffLine(kind: .context, text: j < after.count ? after[j] : before[i])); i += 1; j += 1
            }
        }
        return result
    }

    /// Whether a tool of this name makes a diff (`lines(for:)`).
    static func isEdit(_ name: String) -> Bool { name == "Edit" || name == "MultiEdit" || name == "Write" }

    /// The diff an Edit, MultiEdit or Write call makes; nil for other tools or malformed input.
    public static func lines(for tool: ToolRow) -> [DiffLine]? {
        switch tool.name {
        case "Edit":
            guard let old = tool.input["old_string"]?.stringValue, let new = tool.input["new_string"]?.stringValue else { return nil }
            return lines(old: old, new: new)
        case "MultiEdit":
            guard let edits = tool.input["edits"]?.arrayValue else { return nil }
            return edits.flatMap { edit in
                lines(old: edit["old_string"]?.stringValue ?? "", new: edit["new_string"]?.stringValue ?? "")
            }
        case "Write":
            guard let content = tool.input["content"]?.stringValue else { return nil }
            return lines(old: "", new: content)
        default:
            return nil
        }
    }
}
