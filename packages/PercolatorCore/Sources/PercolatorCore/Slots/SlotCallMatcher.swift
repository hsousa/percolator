import Foundation

/// A command call (`ProviderConnection.isCommandCall`) as the daemon first saw its `tool_use` (#1101).
struct CommandCall: Equatable, Sendable {
    var toolUseID: String
    var seenAt: Date
    /// The message that made it: its calls run in order (#1669).
    var messageID: String?
    /// Told to run in the background: its result comes at once, its shell lives on.
    var isBackground = false
    /// When the daemon first saw its result; nil until then.
    var endedAt: Date?

    /// Its result was in when a shell started at `start`, so that shell is a later call's. One in the foreground ends just
    /// before the next call's shell starts, its result maybe read just after (`tolerance`); a background one's result comes
    /// just after its own shell started, so no tolerance.
    func ended(before start: Date) -> Bool {
        guard let endedAt else { return false }
        return endedAt <= start.addingTimeInterval(isBackground ? 0 : SlotCallMatcher.tolerance)
    }
}

/// One live provider process and the command calls it streamed, oldest first.
struct AgentCommandCalls: Equatable, Sendable {
    var processID: Int32
    var calls: [CommandCall]
}

/// The tool call that started each slot job (#1101). A job's ancestor right under an agent's provider process is the
/// call's shell (Claude Code runs each Bash call as its own `zsh -c` child). The jobs' shells are matched, newest start
/// first, to the newest call not yet taken that the daemon saw at or before the shell's start plus `tolerance`: a
/// backgrounded call that already returned keeps its shell, two calls at once each get theirs. That names the message;
/// its calls run in order, so its shells, oldest first, take its oldest calls that hadn't ended by then (#1669: a call
/// queued behind the one that runs is seen within the tolerance too). Only shells running a job take calls: a hook's or the status line's `sh -c` never steals one. A job under
/// no agent (a terminal's) or under a shell with no call gets none.
enum SlotCallMatcher {
    /// A call's block may reach the daemon just after the CLI spawned its shell.
    static let tolerance: TimeInterval = 1

    /// `jobs`' ids (`<pool>:<seq>`) to the `toolUseID` of the call whose shell runs them; a job with none is absent.
    static func toolUseIDs(jobs: [(id: String, pid: Int32)], agents: [AgentCommandCalls], tree: ProcessTree) -> [String: String] {
        guard !jobs.isEmpty, agents.contains(where: { !$0.calls.isEmpty }) else { return [:] }
        let byProcess = Dictionary(agents.map { ($0.processID, $0) }, uniquingKeysWith: { first, _ in first })
        // Each job's call process: its ancestor right under an agent's (a shell, or the command it exec'd in place).
        var shellOfJob: [String: Int32] = [:]
        var shellsByAgent: [Int32: Set<Int32>] = [:]
        for job in jobs {
            let chain = tree.ancestry(of: job.pid)
            guard let at = chain.firstIndex(where: { byProcess[$0] != nil }), at > 0 else { continue }
            shellOfJob[job.id] = chain[at - 1]
            shellsByAgent[chain[at], default: []].insert(chain[at - 1])
        }
        var callOfShell: [Int32: String] = [:]
        for (agent, shells) in shellsByAgent {
            guard let calls = byProcess[agent]?.calls else { continue }
            // Seen order breaks ties: a later call of one message is the newer.
            var open = Array(calls.indices)
            let ordered = shells.sorted { (tree.started[$0] ?? .distantPast, $0) > (tree.started[$1] ?? .distantPast, $1) }
            var picks: [(shell: Int32, start: Date, call: Int)] = []
            for shell in ordered {
                guard let start = tree.started[shell] else { continue }
                let limit = start.addingTimeInterval(tolerance)
                guard let pick = open.lastIndex(where: { calls[$0].seenAt <= limit }) else { continue }
                picks.append((shell, start, open[pick]))
                open.remove(at: pick)
            }
            for (shell, call) in inMessageOrder(picks, calls: calls) { callOfShell[shell] = calls[call].toolUseID }
        }
        return shellOfJob.compactMapValues { callOfShell[$0] }
    }

    /// `picks` (newest shell first) with each message's shells moved, oldest first, to its oldest calls seen by then and
    /// not ended before; a shell with none left keeps its pick unless another took it.
    private static func inMessageOrder(_ picks: [(shell: Int32, start: Date, call: Int)], calls: [CommandCall]) -> [Int32: Int] {
        var taken: Set<Int> = []
        var out: [Int32: Int] = [:]
        for pick in picks.reversed() {
            let limit = pick.start.addingTimeInterval(tolerance)
            let first = calls[pick.call].messageID.flatMap { message in
                calls.indices.first {
                    calls[$0].messageID == message && !taken.contains($0) && calls[$0].seenAt <= limit
                        && !calls[$0].ended(before: pick.start)
                }
            }
            guard let call = first ?? (taken.contains(pick.call) ? nil : pick.call) else { continue }
            taken.insert(call)
            out[pick.shell] = call
        }
        return out
    }

    /// `jobs`' ids whose whole process chain was read and holds no agent process (#1110): a terminal's or another
    /// tool's job. A chain cut short (a pid gone or unreadable) is unknown, never outside; no live agent = none.
    static func outsideAgents(jobs: [(id: String, pid: Int32)], agents: [AgentCommandCalls], tree: ProcessTree) -> Set<String> {
        guard !agents.isEmpty else { return [] }
        let processes = Set(agents.map(\.processID))
        var outside: Set<String> = []
        for job in jobs where job.pid > 1 {
            let chain = tree.ancestry(of: job.pid)
            // Read up to launchd: a pid gone or unreadable mid-chain may have been an agent's.
            guard chain.count > 1, chain.last == 1, !chain.contains(where: processes.contains) else { continue }
            outside.insert(job.id)
        }
        return outside
    }
}

/// One provider process's command calls as first seen (#1101): a streamed block seen again keeps its first stamp; the
/// newest `maxCalls` kept (older ones have long ended or hold no shell a job could still run under).
struct CommandCallLog: Sendable {
    static let maxCalls = 64
    private(set) var calls: [CommandCall] = []

    mutating func record(_ toolUseID: String, message: String? = nil, isBackground: Bool = false, at time: Date) {
        guard !calls.contains(where: { $0.toolUseID == toolUseID }) else { return }
        calls.append(CommandCall(toolUseID: toolUseID, seenAt: time, messageID: message, isBackground: isBackground))
        if calls.count > Self.maxCalls { calls.removeFirst(calls.count - Self.maxCalls) }
    }

    /// The call's result came (its first one counts); another tool's is ignored.
    mutating func end(_ toolUseID: String, at time: Date) {
        guard let index = calls.firstIndex(where: { $0.toolUseID == toolUseID }), calls[index].endedAt == nil else { return }
        calls[index].endedAt = time
    }
}
