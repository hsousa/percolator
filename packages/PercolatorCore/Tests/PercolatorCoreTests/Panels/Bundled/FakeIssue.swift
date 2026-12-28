import Foundation
import PercolatorProtocol

/// What a fake `gh api graphql` says of one issue beyond `gh issue view`: its status, issue fields and comments. By default
/// a repository with none of them.
struct FakeIssue: Sendable {
    var status: String?
    /// `issueFieldValues` nodes, as aliased by the script.
    var values = "[]"
    /// Oldest first, as `{"author":…,"createdAt":…,"body":…}`; answered with the ids `C1`, `C2`….
    var comments: [JSONValue] = []
    /// Answers in place of the call for the comments, or for the status and fields.
    var commentsFailure: GhAnswer?
    var fieldsFailure: GhAnswer?

    static func isIssue(_ call: [String]) -> Bool {
        call.starts(with: ["api", "graphql"]) && FakeProject.value("query", in: call)?.contains("issue(number:") == true
    }

    static func comment(_ body: String, by author: String? = "kim", at date: String = "2026-12-05T12:00:00Z", hiddenAs reason: String? = nil) -> JSONValue {
        .object([
            "author": author.map { .object(["login": .string($0)]) } ?? .null, "createdAt": .string(date), "body": .string(body),
            "isMinimized": .bool(reason != nil), "minimizedReason": reason.map { .string($0) } ?? .null,
        ])
    }

    func answer(_ call: [String]) -> GhAnswer? {
        guard Self.isIssue(call), let query = FakeProject.value("query", in: call) else { return nil }
        var issue: [String: JSONValue] = [:]
        if let last = query.firstMatch(of: /comments\(last: (\d+)\)/).flatMap({ Int($0.1) }) {
            if let commentsFailure { return commentsFailure }
            let nodes = comments.enumerated().map { index, comment -> JSONValue in
                guard case .object(var node) = comment else { return comment }
                node["id"] = .string("C\(index + 1)")
                return .object(node)
            }
            issue["comments"] = .object(["totalCount": .number(Double(comments.count)), "nodes": .array(Array(nodes.suffix(last)))])
        }
        if query.contains("issueFieldValues(") {
            if let fieldsFailure { return fieldsFailure }
            issue["status"] = status.map { .object(["name": .string($0)]) } ?? .null
            let nodes = try? JSONDecoder().decode(JSONValue.self, from: Data(values.utf8))
            issue["issueFieldValues"] = .object(["nodes": nodes ?? .null])
        }
        let answer: JSONValue = .object(["data": .object(["repository": .object(["issue": .object(issue)])])])
        return .json(String(decoding: (try? JSONEncoder().encode(answer)) ?? Data(), as: UTF8.self))
    }
}
