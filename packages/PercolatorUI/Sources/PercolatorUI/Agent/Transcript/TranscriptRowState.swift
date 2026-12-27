import Observation
import SwiftUI

/// Expanded flags of transcript rows, by row id, and which rows already played their entrance. A table reuses its cells,
/// so a row's view can't own this state; rows read it from the environment when a store is there and keep a local flag
/// otherwise.
@MainActor @Observable
public final class TranscriptRowState {
    /// Suffix of the key a subagent block uses beside its tool call's own (`ToolLine`) key.
    nonisolated static let subagentSuffix = "#subagent"

    /// The row a key belongs to: `<id>#subagent` and `<id>#output` (`ToolLayout.outputSuffix`) live (and re-measure)
    /// with `<id>`.
    static func owner(ofKey key: String) -> String {
        for suffix in [subagentSuffix, ToolLayout.outputSuffix, TodoCard.doneSuffix, PromptNotesKeys.detailsSuffix, PromptNotesKeys.messageSuffix] where key.hasSuffix(suffix) {
            return String(key.dropLast(suffix.count))
        }
        if let row = CodeBlockOptions.row(ofKey: key) ?? TurnGallery.row(ofPickKey: key) { return row }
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
        if let gallery = TurnGallery.row(ofPickKey: id) { return pick(id, in: gallery) }
        setExpanded(id, !isExpanded(id, default: defaultValue))
    }

    /// Picks one of a gallery's images (#1522): the others of the row are off; picked again it stays.
    private func pick(_ key: String, in gallery: String) {
        guard flags[key] != true else { return }
        for other in flags.keys where TurnGallery.row(ofPickKey: other) == gallery { flags[other] = nil }
        flags[key] = true
        onChange?(key)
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

    /// What an agent's rows hold, kept while its table shows another agent (#795).
    struct Snapshot: Equatable {
        var flags: [String: Bool] = [:]
        var entered: Set<String> = []
        var isEmpty: Bool { flags.isEmpty && entered.isEmpty }
    }

    func snapshot() -> Snapshot { Snapshot(flags: flags, entered: entered) }

    /// Holds `snapshot` instead of what it held, only for the rows in `ids` (as `prune`); `onChange` is not called: the
    /// table lays the rows out with it.
    func restore(_ snapshot: Snapshot, keeping ids: Set<String>) {
        if flags != snapshot.flags { flags = snapshot.flags }  // observed: no invalidation for nothing
        entered = snapshot.entered
        prune(keeping: ids)
    }

    /// Forgets every row (its host shows another agent, whose rows may share ids); `onChange` is not called.
    public func reset() {
        if !flags.isEmpty { flags.removeAll() }
        entered.removeAll()
    }

    /// The ids of `rows`, of a group's members (#580, their own expansion keys) and of the rows nested in their subagents.
    public static func ids(in rows: some Sequence<TranscriptRow>) -> Set<String> {
        var result: Set<String> = []
        func visit(_ rows: some Sequence<TranscriptRow>) {
            for row in rows {
                result.insert(row.id)
                // A queued prompt's flags are keyed by the prompt, so they carry over once it is sent.
                if case .queued(let prompt, _) = row { result.insert(prompt.id) }
                if case .toolGroup(let group) = row {
                    result.formUnion(group.members.map(\.id))
                    result.insert(group.foldKey)
                }
                for tool in row.toolRows { visit(tool.children) }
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
