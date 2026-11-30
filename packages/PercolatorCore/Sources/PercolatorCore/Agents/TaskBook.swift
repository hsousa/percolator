import Foundation
import PercolatorProtocol
import Synchronization
import os

/// One agent's tasks as the daemon knows them: Claude's `task_*` signals folded into `AgentTask`s, plus what clients never see
/// (the output file's path, whether a task is a background one). Thread-safe (the runner writes it, the supervisor reads it).
/// Persists through `TaskLog` when something clients or a restart care about changes.
final class TaskBook: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var task: AgentTask
        var outputFile: String?
        var isBackground: Bool
        /// A list of live tasks (not the task's own event) ended it; the task's own terminal event still wins.
        var endedByList: Bool?
    }

    static let maxEntries = Conversation.maxTasks
    static let maxPendingOutputs = 64
    static let maxPathLength = 1024

    private struct State {
        var entries: [Entry]
        var pendingOutputs: [String: String] = [:]
        /// What the row holds now (`fingerprint`).
        var written: [String]
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    private let agent: AgentID
    private let log: TaskLog?
    /// The stored tasks couldn't be read: the row is never replaced, only removed (`clear`).
    private let keepsStoredRow: Bool
    private let state: Mutex<State>
    private let writeLock = Mutex<Void>(())
    /// The tasks the log still had running at load: the previous daemon (or agent) died with them (#494 names them).
    let stoppedAtLoad: [AgentTask]

    /// Loads the agent's log (if any). A task still `running` there lost its process with the daemon or the agent, so it is
    /// `stopped` as of `now`, and that is written back.
    init(agent: AgentID, log: TaskLog?, now: Date) {
        self.agent = agent
        self.log = log
        var loaded: [Entry] = []
        var unread = false
        do { loaded = try log?.load(agent) ?? [] } catch {
            unread = true
            Self.logger.error("task log read failed for \(agent.local, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        keepsStoredRow = unread
        var entries = loaded
        let stamp = Self.whole(now)
        stoppedAtLoad = loaded.map(\.task).filter(\.isRunning)
        for index in entries.indices where entries[index].task.isRunning {
            entries[index].task.status = .stopped
            entries[index].task.endedAt = stamp
            entries[index].endedByList = nil
        }
        state = Mutex(State(entries: entries, written: Self.fingerprint(loaded)))
        persist()
    }

    var tasks: [AgentTask] { state.withLock { $0.entries.map(\.task) } }
    var hasRunning: Bool { state.withLock { $0.entries.contains { $0.task.isRunning } } }
    /// The keys of the running background tasks (`Entry.isBackground`).
    var runningBackgroundKeys: Set<String> { state.withLock { Set($0.entries.filter { $0.task.isRunning && $0.isBackground }.map(\.task.key)) } }

    func entry(taskID: String) -> Entry? {
        let id = Self.cutID(taskID)
        return state.withLock { $0.entries.last { $0.task.id == id } }
    }

    @discardableResult
    func apply(_ signal: TaskSignal, at date: Date) -> [AgentTask] {
        let now = Self.whole(date)
        var signal = signal
        // Identity strings are cut before they become keys or are matched, so a huge id is still one task.
        signal.taskID = Self.cutID(signal.taskID)
        signal.runID = signal.runID.map(Self.cutID)
        signal.toolUseID = signal.toolUseID.map(Self.cutID)
        let changed = state.withLock { [signal] in Self.apply(signal, to: &$0, now: now) }
        persist()
        return changed
    }

    @discardableResult
    func reconcile(live: [LiveTask], at date: Date) -> [AgentTask] {
        let now = Self.whole(date)
        let live = live.map { LiveTask(taskID: Self.cutID($0.taskID), runID: $0.runID.map(Self.cutID)) }
        let changed = state.withLock { state -> [AgentTask] in
            var changed: [AgentTask] = []
            for index in state.entries.indices {
                let entry = state.entries[index]
                guard entry.task.isRunning else { continue }
                if live.contains(where: { Self.matches(entry, taskID: $0.taskID, runID: $0.runID) }) {
                    // Listed: Claude runs it in the background, also a foreground command moved there on its timeout (#616).
                    state.entries[index].isBackground = true
                    continue
                }
                guard entry.isBackground else { continue }
                state.entries[index].task.status = .stopped
                state.entries[index].task.endedAt = now
                state.entries[index].endedByList = true
                changed.append(state.entries[index].task)
            }
            return changed
        }
        persist()
        return changed
    }

    @discardableResult
    func endProcess(at date: Date) -> [AgentTask] {
        let now = Self.whole(date)
        let changed = state.withLock { state -> [AgentTask] in
            var changed: [AgentTask] = []
            for index in state.entries.indices where state.entries[index].task.isRunning {
                state.entries[index].task.status = .stopped
                state.entries[index].task.endedAt = now
                state.entries[index].endedByList = nil
                changed.append(state.entries[index].task)
            }
            return changed
        }
        persist()
        return changed
    }

    /// A turn's `result` ends its foreground tasks: a subagent that is not a background one cannot outlive the turn, so one
    /// still running (its terminal event never came) is `stopped`. Background tasks are left alone.
    @discardableResult
    func endTurn(at date: Date) -> [AgentTask] {
        let now = Self.whole(date)
        let changed = state.withLock { state -> [AgentTask] in
            var changed: [AgentTask] = []
            for index in state.entries.indices where state.entries[index].task.isRunning && !state.entries[index].isBackground {
                state.entries[index].task.status = .stopped
                state.entries[index].task.endedAt = now
                state.entries[index].endedByList = nil
                changed.append(state.entries[index].task)
            }
            return changed
        }
        persist()
        return changed
    }

    /// The agent's conversation was cleared: forgets every task and removes the log row. Takes `writeLock`, so a write in
    /// flight can't bring the row back, and resets `written` so the next `persist` doesn't store an empty one.
    func clear() {
        writeLock.withLock { _ in
            state.withLock { $0 = State(entries: [], written: []) }
            do { try log?.remove(agent) } catch {
                Self.logger.error("task log removal failed for \(self.agent.local, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Merging

    private static func apply(_ signal: TaskSignal, to state: inout State, now: Date) -> [AgentTask] {
        if signal.kind == .output { return recordOutput(signal, in: &state) }
        guard let index = state.entries.lastIndex(where: { matches($0, taskID: signal.taskID, runID: signal.runID) }) else {
            let kind: AgentTask.Kind = signal.taskType == "local_agent" ? .subagent : .command
            let task = AgentTask(
                id: signal.taskID, runID: signal.runID, kind: kind, toolUseID: signal.toolUseID,
                title: signal.title ?? signal.summary ?? "Background task", startedAt: now
            )
            let pendingOutput = state.pendingOutputs.removeValue(forKey: signal.taskID)
            var entry = Entry(task: task, outputFile: pendingOutput, isBackground: signal.isBackgrounded ?? (kind == .command))
            merge(signal, into: &entry, now: now)
            // A background result came first: the task runs in the background whatever its start says (#616).
            if pendingOutput != nil { entry.isBackground = true }
            state.entries.append(entry)
            while state.entries.count > maxEntries { state.entries.remove(at: state.entries.firstIndex { !$0.task.isRunning } ?? 0) }
            return [entry.task]
        }
        var entry = state.entries[index]
        let before = entry
        merge(signal, into: &entry, now: now)
        guard entry != before else { return [] }
        state.entries[index] = entry
        return [entry.task]
    }

    /// A background Bash result: where the output goes and, for a command moved to the background on its timeout (#616),
    /// that it now outlives its turn. Neither is on the wire, so nothing is reported (the change still persists).
    private static func recordOutput(_ signal: TaskSignal, in state: inout State) -> [AgentTask] {
        let path = signal.outputFile.flatMap { $0.utf8.count <= maxPathLength ? $0 : nil }
        if let index = state.entries.lastIndex(where: { $0.task.id == signal.taskID }) {
            if let path { state.entries[index].outputFile = path }
            if signal.isBackgrounded == true { state.entries[index].isBackground = true }
        } else if let path, state.pendingOutputs.count < maxPendingOutputs || state.pendingOutputs[signal.taskID] != nil {
            state.pendingOutputs[signal.taskID] = path
        }
        return []
    }

    /// A signal belongs to the newest entry of its task id whose run it does not contradict (a missing run id on either side matches).
    private static func matches(_ entry: Entry, taskID: String, runID: String?) -> Bool {
        entry.task.id == taskID && (runID == nil || entry.task.runID == nil || entry.task.runID == runID)
    }

    private static func merge(_ signal: TaskSignal, into entry: inout Entry, now: Date) {
        if entry.task.runID == nil { entry.task.runID = signal.runID }
        if let id = signal.toolUseID { entry.task.toolUseID = id }
        if signal.kind == .started {
            if let title = signal.title { entry.task.title = title }
            if let type = signal.taskType { entry.task.kind = type == "local_agent" ? .subagent : .command }
        }
        // The start says either way; a later patch only ever moves a running foreground command to the background (#616).
        if let background = signal.isBackgrounded, signal.kind == .started || background { entry.isBackground = background }
        if let type = signal.subagentType { entry.task.subagentType = type }
        if let prompt = signal.prompt { entry.task.prompt = prompt }
        if signal.tokens != nil || signal.toolUses != nil || signal.durationMs != nil {
            var usage = entry.task.usage ?? AgentTask.Usage()
            usage.tokens = signal.tokens ?? usage.tokens
            usage.toolUses = signal.toolUses ?? usage.toolUses
            usage.durationMs = signal.durationMs ?? usage.durationMs
            entry.task.usage = usage
        }
        if let tool = signal.lastTool { entry.task.lastTool = tool }
        if let summary = signal.summary { entry.task.summary = summary }
        // A foreground command's notification carries an empty path (recorded): it never replaces a known one.
        if let file = signal.outputFile, !file.isEmpty, file.utf8.count <= maxPathLength { entry.outputFile = file }
        if let raw = signal.status { settle(raw, endedAt: signal.endedAt, into: &entry, now: now) }
        entry.task = entry.task.capped()
    }

    /// A terminal status ends a running task (or one a list stopped); "running" and a second terminal word change nothing.
    private static func settle(_ raw: String, endedAt: Date?, into entry: inout Entry, now: Date) {
        let (status, unknown) = status(from: raw)
        guard status != .running, entry.task.isRunning || entry.endedByList == true else { return }
        entry.task.status = status
        entry.task.rawStatus = unknown
        entry.task.endedAt = endedAt.map(whole) ?? now
        entry.endedByList = nil
    }

    /// The status for Claude's word, and the word itself when it is not one this build knows.
    static func status(from raw: String) -> (AgentTask.Status, String?) {
        switch raw {
        case "running", "pending", "in_progress": (.running, nil)
        case "completed", "done", "success": (.completed, nil)
        case "stopped", "killed", "cancelled", "canceled": (.stopped, nil)
        case "failed", "error": (.failed, nil)
        default: (.failed, raw)
        }
    }

    static func whole(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// Same cut as `AgentTask.capped()` applies to identity strings, so a capped id matches itself.
    private static func cutID(_ text: String) -> String {
        text.count > AgentTask.maxNameLength ? String(text.prefix(AgentTask.maxNameLength)) + "…" : text
    }

    // MARK: Persistence

    /// What the row records: a change in any of these is written, a progress tick is not.
    private static func fingerprint(_ entries: [Entry]) -> [String] {
        entries.map {
            let task = $0.task
            // Usage ticks on every progress line; only a finished task's (final) usage is worth a write.
            let usage = task.isRunning ? "" : task.usage.map { "\($0.tokens ?? -1),\($0.toolUses ?? -1),\($0.durationMs ?? -1)" } ?? ""
            return "\(task.key)|\(task.status.rawValue)|\(task.endedAt?.timeIntervalSince1970 ?? -1)|\(task.title)|\($0.outputFile ?? "")"
                + "|\($0.isBackground)|\(task.summary ?? "")|\(usage)|\(task.prompt ?? "")"
        }
    }

    /// Writes run one at a time and each takes its snapshot inside the turn, so an older snapshot never lands after a newer one.
    /// `written` moves only after the row took the snapshot: a failed write is tried again on the next call.
    private func persist() {
        guard let log, !keepsStoredRow else { return }
        writeLock.withLock { _ in
            let snapshot = state.withLock { state -> (entries: [Entry], print: [String])? in
                let current = Self.fingerprint(state.entries)
                return current == state.written ? nil : (state.entries, current)
            }
            guard let snapshot else { return }
            do {
                try log.write(snapshot.entries, for: agent)
                state.withLock { $0.written = snapshot.print }
            } catch {
                Self.logger.error("task log write failed for \(self.agent.local, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
