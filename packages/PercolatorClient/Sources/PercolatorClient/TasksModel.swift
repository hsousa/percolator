import Foundation
import Observation
import PercolatorProtocol

/// What the Tasks tab shows and remembers per window: Running / Finished groups, the live duration of a task, the selected
/// task, which finished rows this client cleared, and the polled output of the selected command. Client state only: the
/// tasks themselves come from `AgentSession.tasks`.
@MainActor @Observable
public final class TasksModel {
    public struct Groups: Equatable, Sendable {
        public var running: [AgentTask]
        public var finished: [AgentTask]
        public var isEmpty: Bool { running.isEmpty && finished.isEmpty }
    }

    public struct Output: Equatable, Sendable {
        public static let maxCharacters = 256 * 1024
        public var text = ""
        public var nextOffset: Int?
        public var headOmitted = false
        public var error: String?
        public var isLoaded = false
        public init() {}
    }

    public static let defaultPollInterval: Duration = .seconds(2)
    /// How many chunks are read back to back once a command has ended (a command can write far more than one chunk right
    /// before it ends); a daemon that never stops saying "more" cannot keep the loop going.
    static let maxDrainReads = 64

    public private(set) var selectedKey: String?
    public private(set) var hiddenFinished: Set<String> = []
    public private(set) var output = Output()
    /// Bumped whenever the output is reset, so a fetch in flight across a selection change can tell.
    @ObservationIgnored private var outputGeneration = 0
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    public init(
        pollInterval: Duration = TasksModel.defaultPollInterval,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.pollInterval = pollInterval
        self.sleep = sleep
    }

    public func groups(for tasks: [AgentTask]) -> Groups {
        Groups(
            running: tasks.filter(\.isRunning).sorted { $0.startedAt < $1.startedAt },
            finished: tasks.filter { !$0.isRunning && !hiddenFinished.contains($0.key) }
                .sorted { ($0.endedAt ?? $0.startedAt) > ($1.endedAt ?? $1.startedAt) }
        )
    }

    public func hasClearableFinished(in tasks: [AgentTask]) -> Bool {
        tasks.contains { !$0.isRunning && !hiddenFinished.contains($0.key) }
    }

    public func clearFinished(in tasks: [AgentTask]) {
        hiddenFinished.formUnion(tasks.filter { !$0.isRunning }.map(\.key))
    }

    public func select(_ key: String?) {
        if key != selectedKey {
            output = Output()
            outputGeneration += 1
        }
        selectedKey = key
        if let key { hiddenFinished.remove(key) }
    }

    /// Deselects a task that is no longer in `tasks`, so it does not reopen if the same task comes back.
    public func dropSelectionIfGone(in tasks: [AgentTask]) {
        guard let key = selectedKey, !tasks.contains(where: { $0.key == key }) else { return }
        select(nil)
    }

    public func selectedTask(in tasks: [AgentTask]) -> AgentTask? {
        selectedKey.flatMap { key in tasks.first { $0.key == key } }
    }

    public nonisolated static func elapsed(of task: AgentTask, now: Date) -> TimeInterval {
        max(0, (task.isRunning ? now : (task.endedAt ?? task.startedAt)).timeIntervalSince(task.startedAt))
    }

    public nonisolated static func durationText(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let (hours, minutes, seconds) = (total / 3600, total % 3600 / 60, total % 60)
        if hours > 0 { return String(format: "%dh %02dm", hours, minutes) }
        if minutes > 0 { return String(format: "%dm %02ds", minutes, seconds) }
        return "\(seconds)s"
    }

    public func pollOutput(
        of key: String, tasks: @MainActor () -> [AgentTask],
        fetch: @MainActor (_ taskID: String, _ offset: Int?) async throws -> TaskOutput
    ) async {
        var drained = 0
        while !Task.isCancelled, selectedKey == key {
            guard let task = tasks().first(where: { $0.key == key }), task.kind == .command else { return }
            let wasRunning = task.isRunning
            let moreWaiting = await load(task.id, key: key, fetch: fetch)
            if !wasRunning {
                // Ended: keep reading while chunks are waiting, so the last lines show, up to a bound.
                drained += 1
                if moreWaiting, drained < Self.maxDrainReads { continue }
                return
            }
            if moreWaiting { continue }
            do { try await sleep(pollInterval) } catch { return }
        }
    }

    /// One fetch; true when the daemon says more is waiting beyond this answer.
    private func load(_ taskID: String, key: String, fetch: @MainActor (String, Int?) async throws -> TaskOutput) async -> Bool {
        let offset = output.nextOffset
        let generation = outputGeneration
        do {
            let answer = try await fetch(taskID, offset)
            // Selecting anything (even A -> B -> A) starts a new output, so an older answer is dropped.
            guard selectedKey == key, generation == outputGeneration, !Task.isCancelled else { return false }
            var next = output
            if offset == nil {
                next.text = answer.text
                next.headOmitted = answer.truncated
            } else if !answer.text.isEmpty {
                next.text += answer.text
            }
            // Characters never outnumber UTF-8 bytes: the O(n) character count runs only when the O(1) byte count is over.
            if next.text.utf8.count > Output.maxCharacters, next.text.count > Output.maxCharacters {
                next.text = String(next.text.suffix(Output.maxCharacters))
                next.headOmitted = true
            }
            next.nextOffset = answer.nextOffset
            next.error = nil
            next.isLoaded = true
            // An empty poll changes nothing: writing it anyway would redraw the whole text every interval (#651).
            if next != output { output = next }
            return offset != nil && answer.truncated
        } catch is CancellationError {
            return false
        } catch {
            if selectedKey == key, generation == outputGeneration, !Task.isCancelled { output.error = (error as? ProtocolError)?.message ?? String(describing: error) }
            return false
        }
    }

    // MARK: A subagent's call (#1279)

    /// Pages `loadCall` reads at most.
    public static let maxCallPages = 20

    /// Whether `conversation` holds tool call `toolUseID` (a subagent's own calls included).
    public nonisolated static func holdsCall(_ toolUseID: String, in conversation: Conversation) -> Bool {
        conversation.items.contains { item in
            guard case .assistant(let message) = item else { return false }
            return message.blocks.contains { if case .toolUse(let use) = $0 { use.id == toolUseID } else { false } }
        }
    }

    /// A subagent's rows hang under its call, which a long run can leave above the loaded window while its turns are
    /// in it: loads older pages until `isLoaded`, up to `maxCallPages`, stopping when nothing older exists or a page
    /// doesn't load (no connection, a replaced window). True once the call is in.
    public func loadCall(
        isLoaded: @MainActor () -> Bool, hasMore: @MainActor () -> Bool, loadOlder: @MainActor () async -> Bool
    ) async -> Bool {
        var pages = 0
        while !isLoaded() {
            guard pages < Self.maxCallPages, hasMore(), !Task.isCancelled else { return false }
            pages += 1
            guard await loadOlder() else { return false }
        }
        return true
    }
}
