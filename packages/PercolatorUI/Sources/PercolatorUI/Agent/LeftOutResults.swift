import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Tool results the loaded window left out (`ToolResult.leftOut`, #1704): which ones the shown rows need, and what a step
/// says while it has none.
enum LeftOutResults {
    /// Asks for results by tool-use id; `retrying`: the person pressed Retry (`AgentSession.loadToolResults`).
    typealias Loader = @MainActor (_ ids: [String], _ retrying: Bool) -> Void

    /// The left-out results `rows` show, in order: each call that is a line of its own, the steps of an opened group and
    /// the rows of an opened subagent. `isExpanded` reads a closed-by-default key of `TranscriptRowState`.
    static func ids(in rows: some Sequence<TranscriptRow>, isExpanded: (String) -> Bool) -> [String] {
        var ids: [String] = []
        for row in rows { collect(row, isExpanded: isExpanded, into: &ids) }
        return ids
    }

    private static func collect(_ row: TranscriptRow, isExpanded: (String) -> Bool, into ids: inout [String]) {
        switch row {
        case .tool(let tool): collect(tool, isExpanded: isExpanded, into: &ids)
        case .toolGroup(let group) where isExpanded(group.foldKey):
            for tool in group.tools { collect(tool, isExpanded: isExpanded, into: &ids) }
        default: break
        }
    }

    private static func collect(_ tool: ToolRow, isExpanded: (String) -> Bool, into ids: inout [String]) {
        if ToolSummary.isSubagent(tool.name) {  // its card shows its rows, never its own result
            guard isExpanded(tool.id + TranscriptRowState.subagentSuffix) else { return }
            for child in tool.children { collect(child, isExpanded: isExpanded, into: &ids) }
        } else if tool.result?.leftOut == true {
            ids.append(tool.id)
        }
    }

    /// The line an opened step shows in its output's place.
    static func note(_ result: ToolResult) -> String {
        switch result.loadProblem {
        case nil: String(localized: "Loading output…", bundle: .module)
        case .failed: String(localized: "Couldn't load the output.", bundle: .module)
        case .gone: String(localized: "This output is no longer stored.", bundle: .module)
        }
    }
}

extension EnvironmentValues {
    /// Fetches left-out tool results into the conversation the transcript shows (#1704); nil: nothing is left out.
    @Entry var loadToolResults: LeftOutResults.Loader?
}

/// `ToolBody`'s twin of `ToolLayout.Body.leftOutNote`.
struct LeftOutOutputNote: View {
    let toolID: String
    let result: ToolResult
    @Environment(\.loadToolResults) private var load

    var body: some View {
        HStack(spacing: Spacing.m) {
            Text(verbatim: LeftOutResults.note(result)).font(.callout).foregroundStyle(.secondary)
            if result.loadProblem == .failed, let load {
                Button { load([toolID], true) } label: { Text("Retry", bundle: .module) }
                    .controlSize(.small)
                    .accessibilityIdentifier("tool-output-retry")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
