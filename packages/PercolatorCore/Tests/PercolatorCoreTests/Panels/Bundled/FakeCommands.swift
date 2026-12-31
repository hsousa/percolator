import Foundation
import PercolatorPanelsKit
import PercolatorProtocol
import Synchronization
@testable import PercolatorCore

/// How a fake `gh` answers.
enum GhAnswer: Sendable {
    case json(String)
    /// Not on PATH (`/usr/bin/env`'s 127).
    case missing
    /// gh's sign-in exit status.
    case signedOut
    /// Exit 1 with this on stderr.
    case failed(String)
    /// Exit 1 with JSON on stdout too: a GraphQL answer with both `data` and `errors`.
    case partial(String, error: String)

    var result: ScriptCommandResult {
        switch self {
        case .json(let text): ScriptCommandResult(status: 0, stdout: Data(text.utf8))
        case .missing: ScriptCommandResult(status: 127, stderr: Data("env: gh: No such file or directory\n".utf8))
        case .signedOut: ScriptCommandResult(status: 4, stderr: Data("To get started with GitHub CLI, please run:  gh auth login\n".utf8))
        case .partial(let text, let message): ScriptCommandResult(status: 1, stdout: Data(text.utf8), stderr: Data("\(message)\n".utf8))
        case .failed(let message): ScriptCommandResult(status: 1, stderr: Data("\(message)\n".utf8))
        }
    }
}

/// Commands a script runs, answered by the first matching `gh` argument prefix; records every `gh` call's arguments (the
/// program name dropped) and every request.
final class FakeCommands: ScriptCommands {
    private let answers: [(prefix: [String], answer: GhAnswer)]
    private let fallback: GhAnswer
    private let project: FakeProject?
    private let issue: FakeIssue
    private let repo: String?
    private let recorded = Mutex<[ScriptCommand]>([])

    /// `issue`, `project` and `repo` (a repository's issues, written as `gh issue list` prints them) answer the GraphQL calls no
    /// prefix matches.
    init(
        _ answers: [(prefix: [String], answer: GhAnswer)] = [], project: FakeProject? = nil, issue: FakeIssue = FakeIssue(), repo: String? = nil,
        fallback: GhAnswer = .json("[]")
    ) {
        self.issue = issue
        self.repo = repo
        self.answers = answers
        self.project = project
        self.fallback = fallback
    }

    /// Whether a call lists a repository's issues.
    static func isRepoList(_ call: [String]) -> Bool {
        call.starts(with: ["api", "graphql"]) && FakeProject.value("query", in: call)?.contains(" issues(first:") == true
    }

    private func repoAnswer(_ call: [String]) -> GhAnswer? {
        guard let repo, Self.isRepoList(call), let issues = try? JSONDecoder().decode([JSONValue].self, from: Data(repo.utf8)) else { return nil }
        let label = FakeProject.value("label", in: call)
        let shown = issues.filter { issue in
            label == nil || issue["labels"]?.arrayValue?.contains { $0["name"]?.stringValue == label } == true
        }
        let nodes = shown.map { issue -> JSONValue in
            guard case .object(var node) = issue else { return issue }
            node["labels"] = .object(["nodes": node["labels"] ?? .array([])])
            let name = "\(FakeProject.value("owner", in: call) ?? "")/\(FakeProject.value("name", in: call) ?? "")"
            node["repository"] = node["repository"] ?? .object(["nameWithOwner": .string(name)])
            return .object(node)
        }
        let answer: JSONValue = .object(["data": .object(["repository": .object(["issues": .object(["nodes": .array(nodes)])])])])
        return .json(String(decoding: (try? JSONEncoder().encode(answer)) ?? Data(), as: UTF8.self))
    }

    var requests: [ScriptCommand] { recorded.withLock { $0 } }
    var calls: [[String]] { requests.filter { $0.arguments.first == "gh" }.map { Array($0.arguments.dropFirst()) } }

    func run(_ requests: [ScriptCommand]) -> [ScriptCommandResult] {
        recorded.withLock { $0 += requests }
        return requests.map { request in
            guard request.arguments.first == "gh" else { return ScriptCommandResult(status: 127) }
            let arguments = Array(request.arguments.dropFirst())
            return (answers.first { arguments.starts(with: $0.prefix) }?.answer ?? issue.answer(arguments) ?? repoAnswer(arguments) ?? project?.answer(arguments) ?? fallback).result
        }
    }
}

/// Checks a printed tree the way the daemon and clients read it.
enum PrintedTree {
    /// Decodes as the wire type and validates against the published tree schema; returns the schema's complaints.
    static func problems(_ tree: JSONValue) throws -> [String] {
        let data = try JSONEncoder().encode(tree)
        let decoded = try JSONDecoder().decode(PanelTree.self, from: data)
        var problems = SchemaValidator(root: PanelSchema.tree).errors(tree)
        if case .unknown(let kind, _) = decoded.body { problems.append("body decodes as unknown \(kind)") }
        return problems
    }

    /// A panel's stdin.
    static func input(
        event: JSONValue = .object(["kind": .string("open")]), state: [String: JSONValue] = [:], props: [String: JSONValue] = [:],
        repo: String? = nil, workItems: [JSONValue]? = nil
    ) -> Data {
        var context: [String: JSONValue] = ["host": .string("studio")]
        if let repo { context["repo"] = .string(repo) }
        if let workItems { context["workItems"] = .array(workItems) }
        let object: JSONValue = .object(["event": event, "state": .object(state), "props": .object(props), "context": .object(context)])
        return (try? JSONEncoder().encode(object)) ?? Data()
    }

    static func rows(_ tree: JSONValue) -> [JSONValue] {
        (tree["body"]?["sections"]?.arrayValue ?? []).flatMap { $0["rows"]?.arrayValue ?? [] }
    }

    /// A toolbar control by id, one in a menu too.
    static func toolbar(_ tree: JSONValue, _ id: String) -> JSONValue? {
        let items = tree["toolbar"]?.arrayValue ?? []
        return (items + items.flatMap { $0["items"]?.arrayValue ?? [] }).first { $0["id"]?.stringValue == id }
    }

    /// The source menu's values, in order.
    static func sources(_ tree: JSONValue) -> [String] {
        toolbar(tree, "source")?["options"]?.arrayValue?.compactMap { $0["value"]?.stringValue } ?? []
    }

    static func action(_ row: JSONValue, verb: String) -> JSONValue? {
        row["actions"]?.arrayValue?.first { $0["action"]?["verb"]?.stringValue == verb }?["action"]
    }
}
