import Foundation
import PercolatorProtocol

/// A GitHub Project behind a fake `gh api graphql`: its views, one view's sort, groups and fields, and its items in board
/// order. It answers only what a query asks for (the page, an issue's extra fields, field values, an issue field's options),
/// so a test fails when the script reads something it didn't ask.
struct FakeProject: Sendable {
    var views: JSONValue
    /// `sortByFields`, `groupByFields`, `verticalGroupByFields` and `fields`; null for a view that is gone.
    var config: JSONValue
    var items: [JSONValue]
    /// What GitHub counts, when not `items`, by the end or cursor read.
    var totals: [String: Int] = [:]
    /// Answers in place of a call: `views`, `config`, or a page's end or cursor (`first`, `last`, `C100`) alone or with
    /// `.content` or `.values`.
    var failures: [String: GhAnswer] = [:]
    /// Every page answers in part, with this on stderr.
    var withheld: String?
    /// Whether a call for field values misses the page's items, as when the list moved since the call for the issues.
    var dropsValues: @Sendable () -> Bool = { false }
    /// Every sub-issue of an issue, by its node id, as `items` (their `fieldValues` are those of an item of `P2`, the project).
    var subIssues: [String: [JSONValue]] = [:]

    static let extras = ["issueType", "parent", "milestone", "assignees"]

    /// The call as `failures` names it; nil for one that isn't GraphQL.
    static func name(_ call: [String]) -> String? {
        guard call.starts(with: ["api", "graphql"]), let query = value("query", in: call), !FakeIssue.isIssue(call) else { return nil }
        if query.contains("subIssues(first:") { return "subIssues" }
        guard value("project", in: call) != nil else { return query.contains("viewer {") ? "views" : "config" }
        let end = value("after", in: call) ?? (query.contains("items(last:") ? "last" : "first")
        return end + (query.contains("fieldValues(") ? ".values" : ".content")
    }

    static func value(_ variable: String, in call: [String]) -> String? {
        call.first { $0.hasPrefix(variable + "=") }.map { String($0.dropFirst(variable.count + 1)) }
    }

    func answer(_ call: [String]) -> GhAnswer? {
        guard let name = Self.name(call), let query = Self.value("query", in: call) else { return nil }
        let end = String(name.prefix { $0 != "." })
        if let failure = failures[name] ?? failures[end] { return failure }
        var data: [String: JSONValue] = [:]
        if name == "views", case .object(let found)? = views["data"] {
            data = found
            if query.contains("view: node(") { data["view"] = config }
        } else if name == "views" {
            return Self.json(views)
        } else if name == "config" {
            data["view"] = config
        } else if name == "subIssues" {
            data = children(call, query: query)
            if let withheld { return .partial(Self.text(.object(["data": .object(data)])), error: withheld) }
        } else {
            data["project"] = page(end, query: query)
            if let withheld { return .partial(Self.text(.object(["data": .object(data)])), error: withheld) }
        }
        return Self.json(.object(["data": .object(data)]))
    }

    private func page(_ end: String, query: String) -> JSONValue {
        let start = end == "last" ? max(items.count - 100, 0) : Int(end.dropFirst()) ?? 0
        let stop = min(start + 100, items.count)
        let nodes = items.indices[start..<stop].map { index -> JSONValue in
            guard case .object(var item) = items[index] else { return items[index] }
            item["id"] = item["id"] ?? .string("I\(index)")
            if !query.contains("fieldValues(") {
                item["fieldValues"] = nil
            } else if !query.contains("IssueFieldSingleSelect {"), case .array(let values)? = item["fieldValues"]?["nodes"] {
                item["fieldValues"] = .object(["nodes": .array(values.map(Self.withoutOptions))])
            }
            if !query.contains("content {") { item["content"] = nil }
            if case .object(var content)? = item["content"] {
                for extra in Self.extras where !query.contains(extra) { content[extra] = nil }
                item["content"] = .object(content)
            }
            return .object(item)
        }
        return .object(["items": .object([
            "totalCount": .number(Double(totals[end] ?? items.count)),
            "nodes": .array(query.contains("fieldValues(") && dropsValues() ? [] : nodes),
            "pageInfo": .object(["hasNextPage": .bool(stop < items.count), "endCursor": .string("C\(stop)")]),
        ])])
    }

    /// `p0: node(id: $p0) { ... on Issue { subIssues(first: 3) … } }` for each issue asked about.
    private func children(_ call: [String], query: String) -> [String: JSONValue] {
        var data: [String: JSONValue] = [:]
        for match in query.matches(of: /(p\d+): node\(id: \$p\d+\) \{ \.\.\. on Issue \{ subIssues\(first: (\d+)\)/) {
            let alias = String(match.1)
            let found = subIssues[Self.value(alias, in: call) ?? ""] ?? []
            let nodes = found.prefix(Int(match.2) ?? 0).map { item -> JSONValue in
                guard case .object(var content)? = item["content"] else { return .null }
                if query.contains("projectItems("), let values = item["fieldValues"] {
                    let other: JSONValue = .object(["project": .object(["id": .string("P9")]), "fieldValues": .object(["nodes": .array([])])])
                    content["projectItems"] = .object(["nodes": .array([other, .object(["project": .object(["id": .string("P2")]), "fieldValues": values])])])
                }
                return .object(content)
            }
            data[alias] = .object(["subIssues": .object(["nodes": .array(nodes)])])
        }
        return data
    }

    private static func withoutOptions(_ value: JSONValue) -> JSONValue {
        guard case .object(var object) = value, case .object(var inner)? = object["issueFieldValue"] else { return value }
        inner["field"] = nil
        object["issueFieldValue"] = .object(inner)
        return .object(object)
    }

    private static func text(_ value: JSONValue) -> String { String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self) }
    private static func json(_ value: JSONValue) -> GhAnswer { .json(text(value)) }
}
