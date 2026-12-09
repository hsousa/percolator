import Foundation
import PercolatorProtocol

/// What Codex's app-server says about threads and models, never read from rollout files (their format is private): the
/// metadata-only `thread/read` that `CodexProvider.hasConversation` asks (never a resume: Codex 0.165.0 refuses a second
/// writer while the agent's own idle server or another process holds the thread, and a read works from any process), and
/// the paged `model/list` catalog.
enum CodexHistory {
    /// `model/list` pages read at most.
    static let maxModelPages = 8

    // MARK: Requests

    /// A metadata-only `thread/read` (no `includeTurns`): the thread's id, cwd, model and effort; an error for a thread
    /// Codex doesn't have ("thread not loaded").
    static func readParams(threadID: String) -> [String: JSONValue] {
        ["threadId": .string(threadID)]
    }

    /// One page of the model catalog (hidden models left out by Codex, and again by `models(from:)`).
    static func modelListParams(cursor: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = ["includeHidden": .bool(false)]
        if let cursor { params["cursor"] = .string(cursor) }
        return params
    }

    /// A page's `nextCursor`, nil at the end (or when it would read the same page again).
    static func nextCursor(of page: JSONValue, after cursor: String?) -> String? {
        guard let next = page["nextCursor"]?.stringValue, !next.isEmpty, next != cursor else { return nil }
        return next
    }

    // MARK: Catalog

    /// The visible models of one `model/list` page: id, display name, description and reasoning efforts, the default
    /// model first (`ModelInfo` has no default flag).
    static func models(from page: JSONValue) -> [ModelInfo] {
        let listed = (page["data"]?.arrayValue ?? []).compactMap { model -> (info: ModelInfo, isDefault: Bool)? in
            guard model["hidden"]?.boolValue != true, let id = model["id"]?.stringValue, !id.isEmpty else { return nil }
            let efforts = (model["supportedReasoningEfforts"]?.arrayValue ?? []).compactMap { $0["reasoningEffort"]?.stringValue }
            let info = ModelInfo(
                value: id, resolvedModel: model["model"]?.stringValue, displayName: model["displayName"]?.stringValue ?? id,
                description: model["description"]?.stringValue, effortLevels: efforts.isEmpty ? nil : efforts
            )
            return (info, model["isDefault"]?.boolValue == true)
        }
        return listed.filter(\.isDefault).map(\.info) + listed.filter { !$0.isDefault }.map(\.info)
    }

    /// The whole catalog, page by page, and each model's default reasoning effort by id; nil when the first page can't
    /// be read.
    static func catalog(server: CodexAppServer) async -> (models: [ModelInfo], defaultEfforts: [String: String])? {
        var models: [ModelInfo] = []
        var defaultEfforts: [String: String] = [:]
        var cursor: String?
        for page in 0 ..< maxModelPages {
            guard let answer = await server.request(CodexWire.modelList, params: modelListParams(cursor: cursor)) else {
                return page == 0 ? nil : (models, defaultEfforts)
            }
            for model in Self.models(from: answer) where !models.contains(where: { $0.value == model.value }) { models.append(model) }
            for model in answer["data"]?.arrayValue ?? [] {
                guard let id = model["id"]?.stringValue, let effort = model["defaultReasoningEffort"]?.stringValue else { continue }
                defaultEfforts[id] = effort
            }
            guard let next = nextCursor(of: answer, after: cursor) else { break }
            cursor = next
        }
        return (models, defaultEfforts)
    }
}
