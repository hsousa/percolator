import Observation
import SwiftUI

/// Expanded flags of transcript rows, by row id, and which rows already played their entrance. A table reuses its cells,
/// so a row's view can't own this state; rows read it from the environment when a store is there and keep a local flag
/// otherwise.
@MainActor @Observable
public final class TranscriptRowState {
    /// Suffix of the key a subagent block uses beside its tool call's own (`ToolLine`) key.
    static let subagentSuffix = "#subagent"
    /// Infix of an answered question's preview key (`previewKey`), one per entry of an `AnsweredQuestionsBlock` row.
    static let previewInfix = "#preview-"

    static func previewKey(_ id: String, entry: Int) -> String { id + previewInfix + String(entry) }

    /// The row a key belongs to: `<id>#subagent` and `<id>#preview-<n>` live (and re-measure) with `<id>`.
    static func owner(ofKey key: String) -> String {
        if key.hasSuffix(subagentSuffix) { return String(key.dropLast(subagentSuffix.count)) }
        if let range = key.range(of: previewInfix, options: .backwards), Int(key[range.upperBound...]) != nil {
            return String(key[..<range.lowerBound])
        }
        return key
    }

    private var flags: [String: Bool] = [:]
    /// Rows that faded in once (`QueuedPromptView`). Not observed: read when a row's view appears, never to redraw it.
    @ObservationIgnored private var entered: Set<String> = []
    /// Called with the id of a row whose expansion changed, so its height may have too.
    @ObservationIgnored public var onChange: ((String) -> Void)?

    public init() {}

    public func isExpanded(_ id: String, default defaultValue: Bool) -> Bool {
        flags[id] ?? defaultValue
    }

    public func setExpanded(_ id: String, _ expanded: Bool) {
        guard flags[id] != expanded else { return }
        flags[id] = expanded
        onChange?(id)
    }

    /// Flips the row's flag (from `default` when unset); what a disclosure button calls.
    public func toggle(_ id: String, default defaultValue: Bool) {
        setExpanded(id, !isExpanded(id, default: defaultValue))
    }

    /// A binding to the row's flag for a `DisclosureGroup`; its setter writes through `setExpanded`.
    public func binding(_ id: String, default defaultValue: Bool) -> Binding<Bool> {
        Binding(get: { self.isExpanded(id, default: defaultValue) }, set: { self.setExpanded(id, $0) })
    }

    /// Whether the row already played its entrance (a recreated or reused cell then shows it at once).
    public func hasEntered(_ id: String) -> Bool { entered.contains(id) }

    /// Records that the row played its entrance; true only the first time, so it fades in once.
    @discardableResult
    public func markEntered(_ id: String) -> Bool { entered.insert(id).inserted }

    /// Forgets rows not in `ids`. Pass nested rows' ids too (`ids(in:)`); a derived key (`owner(ofKey:)`) lives as long
    /// as its row.
    public func prune(keeping ids: Set<String>) {
        let stale = flags.keys.filter { key in !ids.contains(key) && !ids.contains(Self.owner(ofKey: key)) }
        for key in stale { flags[key] = nil }
        entered.formIntersection(ids)
    }

    /// The ids of `rows` and of the rows nested in their subagents.
    public static func ids(in rows: [TranscriptRow]) -> Set<String> {
        var result: Set<String> = []
        func visit(_ rows: [TranscriptRow]) {
            for row in rows {
                result.insert(row.id)
                if case .tool(let tool) = row { visit(tool.children) }
            }
        }
        visit(rows)
        return result
    }
}

/// A plain key rather than `@Entry`: the default is an optional main-actor class, which strict concurrency rejects as a
/// static default of a nonisolated entry.
private struct TranscriptRowStateKey: EnvironmentKey {
    static var defaultValue: TranscriptRowState? { nil }
}

extension EnvironmentValues {
    /// The shared expansion store, or nil where rows keep their own state (previews, other hosts).
    var transcriptRowState: TranscriptRowState? {
        get { self[TranscriptRowStateKey.self] }
        set { self[TranscriptRowStateKey.self] = newValue }
    }
}
