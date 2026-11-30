import Foundation

/// A command call (`ProviderConnection.isCommandCall`) as the daemon first saw its `tool_use` (#1101).
struct CommandCall: Equatable, Sendable {
    var toolUseID: String
    var seenAt: Date
}

/// One live provider process and the command calls it streamed, oldest first.
struct AgentCommandCalls: Equatable, Sendable {
    var processID: Int32
    var calls: [CommandCall]
}

/// The tool call that started each slot job (#1101). A job's ancestor right under an agent's provider process is the
/// call's shell (Claude Code runs each Bash call as its own `zsh -c` child). The jobs' shells are matched, newest start
/// first, to the newest call not yet taken that the daemon saw at or before the shell's start plus `tolerance`: a
/// backgrounded call that already returned keeps its shell, two calls at once each get theirs, calls of one message go
/// in order. Only shells running a job take calls: a hook's or the status line's `sh -c` never steals one. A job under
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
            for shell in ordered {
                guard let start = tree.started[shell] else { continue }
                let limit = start.addingTimeInterval(tolerance)
                guard let pick = open.lastIndex(where: { calls[$0].seenAt <= limit }) else { continue }
                callOfShell[shell] = calls[open[pick]].toolUseID
                open.remove(at: pick)
            }
        }
        return shellOfJob.compactMapValues { callOfShell[$0] }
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

    mutating func record(_ toolUseID: String, at time: Date) {
        guard !calls.contains(where: { $0.toolUseID == toolUseID }) else { return }
        calls.append(CommandCall(toolUseID: toolUseID, seenAt: time))
        if calls.count > Self.maxCalls { calls.removeFirst(calls.count - Self.maxCalls) }
    }
}
