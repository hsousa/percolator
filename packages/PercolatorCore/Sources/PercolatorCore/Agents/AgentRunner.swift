// swiftlint:disable file_length - the runner's process, channel and turn state are private to it, so what writes to the
// process (prompt, pre-turn account check, settings) stays beside it
import Foundation
import PercolatorProtocol
import Synchronization
import os

/// What a runner tells its owner, in order, so the owner can keep session state in step.
enum AgentRunnerUpdate: Equatable, Sendable {
    case turnStarted
    /// The `.turnStarted` that follows is of a turn the idle agent started on its own.
    case selfStarted
    /// A permission request is waiting for the user.
    case waitingForUser
    /// No permission requests are pending any more; the turn continues.
    case resumed
    /// The turn finished; `succeeded` is false for an error result (an interrupt, a failure, a usage limit).
    case turnEnded(succeeded: Bool)
    /// The idle agent started a turn on its own (Claude: for a background task's notification, #484) that shows nothing
    /// yet: the runner holds it (`isInTurn`, prompts queue), but the session's turn state and unread mark stay as they were.
    /// Followed by `.quietTurnEnded`, or by `.turnStarted` … `.turnEnded` when it turns out to be news.
    case quietTurnStarted
    /// The `.quietTurnStarted` turn ended with nothing new for the person (a running task's progress): what it showed (a
    /// wait on the person) goes, the session's unread mark stays as it was.
    case quietTurnEnded
    /// The conversation id the provider reported (Claude: its session id; it changes on /clear and similar).
    case sessionIdentified(String)
    /// The process is gone. Non-nil when it ended abnormally (crash, or mid-turn).
    case exited(AgentExit?)
    /// A turn failed, or the process died, because the provider's login is no longer valid (`ProviderConnection.isAuthFailure`).
    case authFailed
    /// The provider reported a usage limit for the agent's account.
    case limitReached(AgentLimit)
    /// The provider refused the turn's model as not found (`ProviderOutput.modelUnavailable`, #814); before `.turnEnded`.
    /// `ran`: the model the process was launched or reconciled with (nil = the CLI's default).
    case modelUnavailable(ran: String?)
    /// Tokens the context held after a top-level assistant message.
    case contextUsage(Int)
    /// The context window of the model that ran the turn.
    case contextWindow(Int, model: String?)
    /// The subscription windows a `rate_limit_event` reported.
    case usageWindows(fiveHour: UsageWindow?, sevenDay: UsageWindow?)
    /// The models an `initialize` answer offered.
    case catalog([ModelInfo])
    /// The slash commands Claude listed for the agent's folder: the union, so far, of the running launch's `initialize`
    /// answer's `commands` and its init lines' `slash_commands` (either can come first); never empty. Each launch starts
    /// a new union, so the latest launch's replaces the stored list.
    case commands([String])
    /// The descriptions and hints an `initialize` answer gave its commands (sanitized, never empty); merged into the
    /// host's by name (`StateStore.mergeSlashCommandDetails`).
    case commandDetails([SlashCommandDetail])
    /// The account's plan a successful `initialize` answer reported (`ParsedResponse.initialized`); nil: none.
    case plan(String?)
    /// What Claude says it runs with. Partial: only the fields Claude reported are set.
    case effective(AgentSettings)
    /// How many of the agent's tasks are running, sent when it changes (`TaskBook`).
    case runningTasks(Int)
    /// What the agent waits on the person for (the first pending request and how many wait); nil when nothing does.
    case pendingRequest(PendingRequestSummary?)
    /// The prompt cache TTL (seconds) the turn's last top-level reply wrote with (`ProviderOutput.cacheTTL`).
    case cacheTTL(Int)
    /// true before everything a housekeeping turn (`TurnKind.idleCompaction`, #449) reports, false right after its end
    /// (its last update): what comes between changes no turn state the person sees.
    case housekeeping(Bool)
    /// Whether the running process takes messages into a running turn (`Agent.deliversMidTurn`, #1512); false when it ends.
    case deliversMidTurn(Bool)
    /// A turn read delivered message `id`: its row is published, and written with its removal from the stored queue.
    case deliveryRead(String)
    /// The provider's quick answer to a delivered message no turn read yet.
    case deliveryReplied(QuickReply)
    /// Delivered messages no turn will read: back to waiting in the queue. `paused`: their turn was cut short, so nothing
    /// sends them until the person does.
    case deliveriesReturned([String], paused: Bool)

    /// Whether this reports status (usage, context, catalog, commands, plan, settings) rather than the turn's lifecycle.
    var isStatus: Bool {
        switch self {
        case .contextUsage, .contextWindow, .usageWindows, .catalog, .commands, .commandDetails, .plan, .effective, .cacheTTL, .deliversMidTurn: true
        case .turnStarted, .waitingForUser, .resumed, .turnEnded, .quietTurnStarted, .quietTurnEnded, .sessionIdentified, .exited, .authFailed, .limitReached, .runningTasks,
             .pendingRequest, .housekeeping, .modelUnavailable, .selfStarted, .deliveryRead, .deliveryReplied, .deliveriesReturned: false
        }
    }
}

/// What a turn is for.
enum TurnKind: Sendable, Equatable {
    /// A prompt the person (or their queue) sent.
    case prompt
    /// The daemon's idle compaction (#449): no prompt row, no turn result, no exit or stop row; its compaction notice
    /// is published live like any notice and the process retires once it ends.
    case idleCompaction
    /// The daemon continuing a turn a restart cut short (#494): a turn like any other, except that its prompt row is an
    /// info notice with this text.
    case continuation(notice: String)
    /// The daemon telling a parent session what its children did (#700): a turn like any other, except that its prompt
    /// row is an info notice with this text (never the person's message).
    case childEvent(notice: String)
    /// The daemon relaying another session's message (#701): like `childEvent`, an info notice naming the sender.
    case sessionMessage(notice: String)
    /// The merge queue giving work back (#1591): like `childEvent`, with what the landing did (#1607).
    case mergeQueue(notice: String, landing: LandingSummary)
}

extension PendingRequestSummary {
    /// Longest `detail`, ellipsis included.
    static let maxDetailLength = 120

    /// The summary of `requests` (oldest first): the first one's tool and detail, and how many wait. Nil when none do.
    static func make(from requests: [PermissionRequest]) -> PendingRequestSummary? {
        guard let first = requests.first else { return nil }
        var detail = first.description
        if detail?.isEmpty != false {
            detail = first.questions?.first?.question ?? first.input.objectValue?["command"]?.stringValue
                ?? first.input.objectValue?.sorted { $0.key < $1.key }.compactMap { $0.value.stringValue }.first
        }
        if let text = detail, text.count > maxDetailLength { detail = String(text.prefix(maxDetailLength - 1)) + "…" }
        return PendingRequestSummary(
            requestID: first.id, kind: first.questions != nil ? .question : .approval, tool: first.toolName,
            detail: detail?.isEmpty == false ? detail : nil, count: requests.count
        )
    }
}

/// Updates (and barriers) waiting for the pump, in order. Bounded by coalescing instead of by dropping: an update identical
/// to the undelivered tail is redundant, and a `.resumed` right after an undelivered `.waitingForUser` cancels it, so a
/// runaway agent flooding permission requests and cancellations can't grow the queue while the reporter lags.
final class DeliveryQueue: Sendable {
    enum Item: Sendable {
        case update(AgentRunnerUpdate)
        /// Resumed once everything queued before it has been reported.
        case barrier(CheckedContinuation<Void, Never>)
    }

    private struct State {
        var items: [Item] = []
        var head = 0
        var waiter: CheckedContinuation<Item?, Never>?
        var finished = false
    }

    private let state = Mutex(State())

    /// Updates not yet taken by the pump.
    var count: Int { state.withLock { $0.items.count - $0.head } }

    func push(_ update: AgentRunnerUpdate) {
        enqueue(.update(update))
    }

    func pushBarrier(_ continuation: CheckedContinuation<Void, Never>) {
        enqueue(.barrier(continuation))
    }

    /// The permission-state updates (`.pendingRequest`, `.waitingForUser`, `.resumed`) at the undelivered tail, back to the
    /// first other item: the only ones coalescing may touch, so nothing is ever reordered across a turn boundary.
    private static func isPermissionState(_ item: Item) -> Bool {
        guard case let .update(update) = item else { return false }
        switch update {
        case .pendingRequest, .waitingForUser, .resumed: return true
        default: return false
        }
    }

    /// A `.resumed` cancels an undelivered `.waitingForUser` (summary updates between them stay): neither is delivered.
    private static func cancelsUndeliveredWait(in items: inout [Item], head: Int, by update: AgentRunnerUpdate) -> Bool {
        guard update == .resumed else { return false }
        var index = items.count - 1
        while index >= head, isPermissionState(items[index]) {
            if case .update(.waitingForUser) = items[index] {
                items.remove(at: index)
                return true
            }
            if case .update(.resumed) = items[index] { return false }
            index -= 1
        }
        return false
    }

    /// A newer `.pendingRequest` replaces an undelivered one in the same stretch of permission-state updates (it is
    /// removed here and the newer one appended by the caller); a `.waitingForUser` already undelivered there, with no
    /// `.resumed` after it, makes another redundant (returns true).
    private static func coalescesPermissionState(in items: inout [Item], head: Int, with update: AgentRunnerUpdate) -> Bool {
        var index = items.count - 1
        while index >= head, isPermissionState(items[index]) {
            switch (items[index], update) {
            case (.update(.pendingRequest), .pendingRequest):
                items.remove(at: index)
                return false
            case (.update(.waitingForUser), .waitingForUser):
                return true
            case (.update(.resumed), .waitingForUser):
                return false
            default:
                index -= 1
            }
        }
        return false
    }

    private func enqueue(_ item: Item) {
        let (waiter, rejected) = state.withLock { state -> (CheckedContinuation<Item?, Never>?, Bool) in
            if state.finished { return (nil, true) }
            if case let .update(update) = item, state.head < state.items.count, case let .update(last) = state.items[state.items.count - 1] {
                if last == update { return (nil, false) }
                if Self.cancelsUndeliveredWait(in: &state.items, head: state.head, by: update) { return (nil, false) }
            }
            if case let .update(update) = item, Self.coalescesPermissionState(in: &state.items, head: state.head, with: update) {
                return (nil, false)
            }
            if let waiter = state.waiter {
                state.waiter = nil
                return (waiter, false)
            }
            state.items.append(item)
            return (nil, false)
        }
        if let waiter { waiter.resume(returning: item) }
        // A barrier pushed after `finish` has nothing left to wait for.
        if rejected, case let .barrier(continuation) = item { continuation.resume() }
    }

    /// No more pushes; `next` returns what is queued, then nil.
    func finish() {
        let waiter = state.withLock { state -> CheckedContinuation<Item?, Never>? in
            state.finished = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: nil)
    }

    func next() async -> Item? {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> (Item?, Bool) in
                if state.head < state.items.count {
                    let item = state.items[state.head]
                    state.head += 1
                    if state.head == state.items.count {
                        state.items.removeAll(keepingCapacity: true)
                        state.head = 0
                    }
                    return (item, true)
                }
                if state.finished { return (nil, true) }
                state.waiter = continuation
                return (nil, false)
            }
            if ready.1 { continuation.resume(returning: ready.0) }
        }
    }
}

/// What a launch runs: the process, the resolved settings its flags carry (read at the moment of the spawn) and how it
/// begins its conversation (the handshake's `HandshakeContext`).
struct LaunchPlan: Sendable {
    var configuration: ProcessConfiguration
    var settings: AgentSettings
    var conversation: ConversationStart
    /// Runs once the launch is over: its process ended (whether or not the runner still holds it), or it never spawned.
    /// What the launch was lent (its MCP token and config file) goes back here.
    var release: (@Sendable () async -> Void)?
    /// Asked before each prompt to the process once it is warm.
    var outsideTurns: (any OutsideTurnsWatch)?

    init(
        configuration: ProcessConfiguration, settings: AgentSettings, conversation: ConversationStart,
        outsideTurns: (any OutsideTurnsWatch)? = nil, release: (@Sendable () async -> Void)? = nil
    ) {
        self.outsideTurns = outsideTurns
        self.configuration = configuration
        self.settings = settings
        self.conversation = conversation
        self.release = release
    }
}

/// Drives one agent's provider process: launches it on demand, feeds it prompts and permission answers,
/// publishes what it says to the `ConversationHub`, and retires it after `idleTimeout` without a turn.
/// One process serves many turns; the next prompt after an exit launches (and resumes) a new one.
///
/// Updates are queued synchronously, in the same actor step that changes state, and delivered to the
/// reporter one at a time by a single pump task. So the owner always sees them in the order the runner's
/// state changed, however slow the reporter is and however calls interleave at suspension points.
actor AgentRunner {
    typealias Launcher = @Sendable () async throws -> ProcessConfiguration
    /// A launch that also says which resolved settings its flags carry and how it begins its conversation.
    typealias SettingsLauncher = @Sendable () async throws -> LaunchPlan
    typealias Reporter = @Sendable (AgentRunnerUpdate) async -> Void

    /// Its executor: task signals are synchronous database writes (`TaskBook`), which never run on a cooperative-pool thread.
    private let executorQueue = DispatchSerialQueue(label: "dev.percolator.daemon.agent-runner", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { executorQueue.asUnownedSerialExecutor() }

    let agentID: AgentID
    private let hub: ConversationHub
    private let now: @Sendable () -> Date
    private let registry: ProcessGroupRegistry
    private let tasks: TaskBook
    private let deliveries = DeliveryQueue()
    private(set) var process: ManagedProcess?
    /// The command calls `commandLogOwner` streamed (#1101); a new process starts a new log.
    private var commandLog = CommandCallLog()
    private weak var commandLogOwner: ManagedProcess?
    private var reader: Task<Void, Never>?
    /// An idle process being terminated. A new launch (and `stop()`) waits for it, so two processes never
    /// share a session, and its `.exited(nil)` is queued before anything from the next turn.
    private var retiring: Task<Void, Never>?
    /// The running process's watch for turns it hasn't seen (`LaunchPlan.outsideTurns`); replaced with each spawn.
    private var outsideTurns: (any OutsideTurnsWatch)?
    /// The watch saw turns the person hasn't been told about yet.
    private var outsideTurnsUnreported = false
    /// Builds a fresh connection for each spawn.
    private let makeConnection: @Sendable () -> any ProviderConnection
    /// The running (or last) process's codec; replaced with each spawn.
    private(set) var connection: any ProviderConnection
    private var pending: [String: PermissionRequest] = [:]
    /// `pending`'s ids in the order the requests arrived (a dictionary has none), for the summary's first request.
    private var pendingOrder: [String] = []
    private var inTurn = false
    /// Messages sent into the running turn that no turn read yet, in the order sent (`AgentRunner+Delivery`, #1512).
    var unread: [UnreadDelivery] = []
    /// The running process takes deliveries (`ProviderConnection.takesDeliveries`).
    var takesDeliveries = false
    /// Messages a turn of this process read: a quick reply that comes after goes to the transcript.
    var readDeliveries: Set<String> = []
    /// The last turn ended with messages unread and the provider is about to start one for them (`runsUnreadDeliveries`):
    /// the runner holds that turn until it reads the first.
    var awaitsUnreadTurn = false
    var unreadTurnTimer: Task<Void, Never>?
    /// The turn in flight is one the agent started on its own while idle (`beginWokenTurn`, #484); nil otherwise.
    private var wokenTurn: WokenTurn?
    /// The person interrupted the quiet woken turn (an interrupt, Send now): its error result is theirs, not news.
    private var wokenInterrupted = false
    /// The ending turn's result said a background task's notification started it (`ProviderOutput.taskNotificationTurn`).
    private var taskNotificationResult = false
    /// The prompts the ending turn's result said it answered (`ProviderOutput.answeredPrompts`).
    private var answeredPrompts: [String] = []
    /// The id of the last prompt written (`TurnRequest.promptID`).
    private var promptID: String?
    /// The prompt whose turn `interruptGraceElapsed` ended: a result for it that arrives after all is dropped.
    private var abandonedPrompt: String?
    /// The last interrupt written (`ProviderConnection.interrupt(requestID:)`), whose success answer arms `interruptGrace`.
    private var interruptRequestID: String?
    private var interruptGraceTimer: Task<Void, Never>?
    /// Identifies the armed grace; a timer that fires with a stale value does nothing.
    private var interruptGraceGeneration = 0
    /// A background task stopped running since the last turn ended: the turn it wakes is news.
    private var taskEndedSinceTurn = false
    /// `startTurn` calls waiting for a woken turn that began under them to end (#484).
    private var wokenTurnWaiters: [CheckedContinuation<Void, Never>] = []
    /// The turn in flight is a housekeeping one (`TurnKind.idleCompaction`); cleared, with `.housekeeping(false)`, at its end.
    private var silentTurn = false
    /// The compaction notice the housekeeping turn published (logged at its end).
    private var silentNotice: AgentNotice?
    /// Set while an agent-requested compaction (#1333) runs: its boundary notice gets "by agent" and the agent's `next`.
    private var agentCompaction: AgentCompactionAnnotation?
    /// The `origin` the current (or last) turn's prompt was queued with.
    private var turnOrigin: PromptOrigin?
    /// An agent-requested compaction (#1333) is the running turn: a resent `session_compact` finds nothing queued by then.
    var isAgentCompacting: Bool { inTurn && turnOrigin == .agentCompaction }
    /// The cache TTL the turn's replies reported last (`ProviderOutput.cacheTTL`), stamped on its result (`stamped`).
    private var turnCacheTTL: Int?
    private var expectingExit = false
    /// Whether the stop being handled publishes its synthetic "stopped" result (the store keeps what is published).
    private var recordsStop = true
    private var idleTimeout: Duration = .seconds(900)
    private var idleTimer: Task<Void, Never>?
    /// Identifies the armed idle timer; a timer that fires with a stale value does nothing.
    private var timerGeneration = 0
    /// Bumped by `stop()`; a `startTurn` that began earlier fails instead of launching or writing.
    private var stopGeneration = 0
    /// Bumped by each prompt written; a prompt's failed answer ends its turn only while it is still the one running.
    private var turnGeneration = 0
    /// True while a `startTurn` is between claiming the turn and writing the prompt (or failing).
    private var starting = false
    /// Whether the turn being started has published its prompt (the `userMessage`, then `.turnStarted`). Until then (the
    /// launch and its handshake) a stop or a crash ends no turn: a stop just ends the process, a crash fails the start.
    private var promptPublished = false
    /// An interrupt asked for while the turn was starting: before the prompt was published it fails the start, after
    /// that it is written right after the prompt (`startTurn`), so it is never lost.
    private var interruptWhileStarting = false
    /// An interrupt the connection couldn't encode yet (Codex can't name the turn before it answers the prompt): it is
    /// sent once the prompt's answer arrives (`promptAnswered`), unless the turn ended first.
    private var interruptUnsent = false
    /// Run when the provider refuses the current turn's prompt (an error answer, `promptFailed`): what the caller gave
    /// `startTurn` as `onRefused`, cleared by the next start.
    private var refusedHandler: (@Sendable () async -> Void)?
    /// What a start whose process ended before the prompt was published throws (set by `ended`).
    private var startFailure: ProtocolError?
    private var startSettledWaiters: [CheckedContinuation<Void, Never>] = []
    /// `startTurn` calls waiting for an exited process's reader to run `ended()` before they claim the turn (#401).
    private var endedProcessWaiters = 0

    /// How long an idle retirement waits after SIGTERM before SIGKILL (a test lengthens it to tell an expedited retirement from a waited-out one).
    private let retirementGrace: Duration
    static let outsideTurnsNotice =
        "This conversation continued outside Percolator. The agent has those turns, but they aren't shown here."
    static let outsideTurnsMissedNotice =
        "This conversation continued outside Percolator. The agent was still working on a background task, so it doesn't have those turns."
    static let defaultControlTimeout: Duration = .seconds(10)
    /// How long a control request waits for the provider's answer (a handshake step may say otherwise).
    private let controlTimeout: Duration
    /// How long after an acknowledged interrupt a turn may stay silent, without a result, before the runner ends it (#992).
    static let interruptGrace: Duration = .seconds(10)
    /// How long a new process may print no protocol line at all before the runner gives up on it (#1642). Long: a
    /// SessionStart hook holds back everything Claude says, the `initialize` answer included.
    static let silenceLimit: Duration = .seconds(120)
    static func silentMessage(_ name: String) -> String {
        """
        \(name) started but didn't answer for 2 minutes, so Percolator ended it. Send the message again to restart it. If this \
        keeps happening, update \(name) and Percolator.
        """
    }
    /// Its own clock, which stands still while the Mac sleeps: a process asleep with it isn't silent.
    private let silenceClock: any Clock<Duration>
    /// Runs until the process's first protocol line (`armSilenceLimit`).
    private var silenceTimer: Task<Void, Never>?
    private let clock: any Clock<Duration>
    /// The idle timer's clock; apart from `clock` so a test drives one without the other's sleepers (#1160).
    private let idleClock: any Clock<Duration>
    /// The running process's control requests; replaced with each spawn.
    private var control: ControlChannel?
    /// A settings change failed on the running process: it is retired once idle, so the next prompt relaunches with the
    /// settings as launch flags.
    private var retireWhenIdle = false
    /// The resolved settings the running process has: its launch flags, then each `reconcile` target. nil with no process.
    private var processSettings: AgentSettings?
    /// The fields `apply` changed during the turn in flight. A later `init` of that turn (Claude's after a compaction) still
    /// names what the turn began with, so it isn't believed for these.
    private var changedInTurn = AgentSettings()
    /// The running task count last sent to the owner (`publishTasks`).
    private var reportedRunning = 0
    /// The resolved settings last launched or reconciled, kept across exits (what `effective` was last made from).
    private var lastSettings: AgentSettings?
    /// The slash commands the running process has reported so far (its `initialize` answer and init lines, merged in
    /// arrival order); reset with each spawn, so a later launch's lists replace an earlier one's.
    private var processCommands: [String] = []

    init(
        agentID: AgentID, hub: ConversationHub, now: @escaping @Sendable () -> Date = { Date() },
        registry: ProcessGroupRegistry = .shared, tasks: TaskBook? = nil, retirementGrace: Duration = .seconds(3),
        controlTimeout: Duration = AgentRunner.defaultControlTimeout, clock: any Clock<Duration> = ContinuousClock(),
        idleClock: any Clock<Duration> = ContinuousClock(), silenceClock: any Clock<Duration> = SuspendingClock(),
        makeConnection: @escaping @Sendable () -> any ProviderConnection = { ClaudeConnection() },
        report: @escaping Reporter
    ) {
        self.makeConnection = makeConnection
        connection = makeConnection()
        self.retirementGrace = retirementGrace
        self.controlTimeout = controlTimeout
        self.clock = clock
        self.idleClock = idleClock
        self.silenceClock = silenceClock
        self.agentID = agentID
        self.hub = hub
        self.now = now
        self.registry = registry
        self.tasks = tasks ?? TaskBook(agent: agentID, log: nil, now: now())
        let queue = deliveries
        Task {
            while let delivery = await queue.next() {
                switch delivery {
                case .update(let update): await report(update)
                case .barrier(let waiter): waiter.resume()
                }
            }
        }
    }

    deinit { deliveries.finish() }

    var isProcessRunning: Bool { process != nil }
    /// Calls waiting for a turn start in flight to settle (for tests).
    var startSettledWaiterCount: Int { startSettledWaiters.count }
    /// Prompts waiting for the exit of a process that ended on its own to be handled first (for tests).
    var endedProcessWaiterCount: Int { endedProcessWaiters }
    /// How many times `stop()` was called (for tests).
    var stopCount: Int { stopGeneration }
    /// Whether the runner still holds a provider process: false once it handled that process's exit (tests).
    var holdsProcess: Bool { process != nil }
    /// What the live process wrote to stderr so far (tests).
    var stderrText: String? { process?.stderrText }
    /// The live provider process's pid (port attribution, #257); nil when none runs or it has exited.
    var processID: Int32? {
        guard let process, process.termination == nil else { return nil }
        return process.pid
    }

    /// The live process's command calls (#1101, `SlotCallMatcher`); nil when none runs.
    func commandCalls() -> AgentCommandCalls? {
        guard let process, process.termination == nil else { return nil }
        return AgentCommandCalls(processID: process.pid, calls: commandLogOwner === process ? commandLog.calls : [])
    }

    /// Stamps `blocks`' command calls of `source` (a new process starts a new log).
    private func recordCommandCalls(_ blocks: AssistantBlocks, from source: ManagedProcess) {
        for case .toolUse(let use) in blocks.blocks where connection.isCommandCall(use) {
            if commandLogOwner !== source { (commandLog, commandLogOwner) = (CommandCallLog(), source) }
            commandLog.record(use.id, message: blocks.messageID, isBackground: connection.isBackgroundCommand(use), at: now())
        }
    }

    func enqueue(_ update: AgentRunnerUpdate) {
        deliveries.push(update)
    }

    /// Returns once every update queued so far has been reported.
    private func flushReports() async {
        await withCheckedContinuation { deliveries.pushBarrier($0) }
    }

    /// Sends `text` as a new turn, launching the process with `launch` first if none is running.
    /// Returns once the prompt is written; the turn's progress arrives as hub events and updates.
    /// Fails if `stop()` is called while it is launching; a `startTurn` after `stop()` returns starts afresh.
    func startTurn(_ text: String, attachments: [ResolvedAttachment] = [], idleTimeout: Duration, launch: Launcher) async throws {
        try await startTurn(text, attachments: attachments, idleTimeout: idleTimeout, launchWithSettings: {
            LaunchPlan(configuration: try await launch(), settings: AgentSettings(), conversation: .new(id: nil))
        })
    }

    /// `startTurn` for a launch whose flags carry resolved settings, which `reconcile` then diffs against. With
    /// `checksAccount` (the agent runs on a stored account) the provider's `accountCheck` is asked on the running process
    /// first: a signed-out answer fails the turn once (`.authFailed`, one failed result) without sending the prompt.
    /// `kind` `.idleCompaction`: a housekeeping turn (`TurnKind`), bracketed by `.housekeeping(true/false)` updates.
    /// `preamble` goes to the provider ahead of `text` (`TurnRequest.preamble`), never in the published message. Returns
    /// whether the prompt was written (false: refused for a signed-out account, nothing sent). `onRefused` runs if the
    /// provider then answers the written prompt with an error (a connection that `answersPrompts`).
    @discardableResult
    func startTurn(
        _ text: String, attachments: [ResolvedAttachment] = [], idleTimeout: Duration, checksAccount: Bool = false, kind: TurnKind = .prompt,
        queued: String? = nil, origin: PromptOrigin? = nil, next: String? = nil, notes: PromptNotes? = nil, preamble: String? = nil,
        onRefused: (@Sendable () async -> Void)? = nil, launchWithSettings launch: SettingsLauncher
    ) async throws -> Bool {
        let generation = stopGeneration
        // A turn the agent woke for on its own can begin after the caller saw it idle (#484): this prompt goes once that
        // turn ends, unless it waits on the person (then busy, like any turn).
        while wokenTurn != nil, pending.isEmpty {
            await withCheckedContinuation { wokenTurnWaiters.append($0) }
        }
        guard !inTurn else {
            throw ProtocolError(code: .sessionBusy, message: "The agent is still working on the previous prompt")
        }
        // A process that exited on its own (an idle crash) is held until its reader runs `ended()` (after its grace and
        // release). Wait for that before claiming the turn, so its exit is handled as the idle exit it was and this
        // prompt relaunches instead of being sent to it (#401).
        while let process, process.termination != nil, let reader {
            endedProcessWaiters += 1
            await reader.value
            endedProcessWaiters -= 1
            guard !inTurn else {
                throw ProtocolError(code: .sessionBusy, message: "The agent is still working on the previous prompt")
            }
        }
        guard generation == stopGeneration else {
            throw ProtocolError(code: .launchFailed, message: "The agent was stopped while \(name) was starting")
        }
        if hasOutsideTurns() {
            // Never compacted: the program that added them may still be using the conversation.
            guard kind != .idleCompaction else {
                throw ProtocolError(code: .sessionBusy, message: "The conversation continued outside Percolator")
            }
            retireOutdated()
        }
        // Claimed before any await so a concurrent call can't start a second turn.
        inTurn = true
        starting = true
        promptPublished = false
        interruptWhileStarting = false
        interruptUnsent = false
        refusedHandler = nil
        startFailure = nil
        turnCacheTTL = nil
        changedInTurn = AgentSettings()
        cancelInterruptGrace()
        answeredPrompts = []
        agentCompaction = origin == .agentCompaction ? AgentCompactionAnnotation(next: next) : nil
        turnOrigin = origin
        if kind == .idleCompaction {
            // First, so the owner knows before anything this turn reports (a launch failure too).
            silentTurn = true
            silentNotice = nil
            enqueue(.housekeeping(true))
        }
        defer { finishStarting() }
        cancelIdleTimer()
        self.idleTimeout = idleTimeout
        do {
            if process == nil { try await spawn(launch, generation: generation) }
        } catch {
            inTurn = false
            let failure = (error as? ProtocolError) ?? ProtocolError(code: .launchFailed, message: "Couldn't start \(name): \(error)")
            // No process was spawned, so nothing else will report this. Queued here (not written by the owner)
            // so it is ordered with every other update; a failure caused by `stop()` is not a launch failure.
            if failure.code == .launchFailed, generation == stopGeneration, process == nil {
                enqueue(.exited(AgentExit(reason: .launchFailed, message: failure.message, at: now())))
                await flushReports()
            }
            endSilentTurn()
            throw failure
        }
        // The last turn's end is recorded before this prompt's row: what waited for that end comes first (#1630).
        await flushReports()
        guard let process, generation == stopGeneration else {
            inTurn = false
            endSilentTurn()
            throw startFailure ?? ProtocolError(code: .launchFailed, message: "\(name) exited before the prompt was sent")
        }
        if interruptWhileStarting {
            // The person stopped a turn that hasn't begun: nothing is sent, and the process (started fine) stays.
            inTurn = false
            endSilentTurn()
            scheduleIdleTimer()
            throw ProtocolError(code: .launchFailed, message: "Interrupted before \(name) got the prompt")
        }
        // Queued, and delivered, before writing, so nothing the provider says in reply can be reported ahead of it.
        // A housekeeping turn has no prompt row; nor has an agent-requested compaction's prompt (its notice says it all).
        if case let .continuation(notice) = kind {
            hub.publish(.notice(AgentNotice(level: .info, text: notice, sentAt: now())), for: agentID)
        } else if case let .childEvent(notice) = kind {
            hub.publish(.notice(AgentNotice(level: .info, text: notice, sentAt: now())), for: agentID)
        } else if case let .sessionMessage(notice) = kind {
            hub.publish(.notice(AgentNotice(level: .info, text: notice, sentAt: now())), for: agentID)
        } else if case let .mergeQueue(notice, landing) = kind {
            hub.publish(.notice(AgentNotice(level: .info, text: notice, sentAt: now(), landing: landing)), for: agentID)
        } else if !silentTurn, origin == nil {
            let placed = PromptSegments.placed(text, attachments: attachments)
            hub.publish(.userMessage(UserMessage(
                id: UUID().uuidString.lowercased(), text: PromptSegments.displayText(text, attachments: attachments), parentToolUseID: nil, sentAt: now(),
                attachments: placed.isEmpty ? nil : placed, notes: notes
            )), for: agentID, queued: queued)
        }
        promptPublished = true
        enqueue(.turnStarted)
        await flushReports()
        // A stop or crash during the flush has already ended the turn and queued the exit.
        guard self.process === process else {
            throw ProtocolError(code: .launchFailed, message: "\(name) exited before the prompt was sent")
        }
        if checksAccount, try await accountSignedOut(on: process) {
            // Like a turn the provider refused for its login (`isAuthFailure`): one failed result, the account flagged,
            // and nothing sent. The process (holding the login it read at launch) is ended: the next turn relaunches and
            // reads the account's credentials again.
            enqueue(.authFailed)
            let result = TurnResult(isError: true, subtype: "failed", text: Self.signedOutMessage(name), durationMs: nil, costUSD: nil)
            apply(.event(.turnCompleted(result)), from: process)
            finishStarting()
            retireNowIfIdle()
            return false
        }
        let answered = connection.capabilities.answersPrompts
        let requestID: String
        if answered, let control {
            requestID = await control.newRequestID()
            // A stop or crash while the id was made has already ended the turn.
            guard self.process === process else {
                throw ProtocolError(code: .launchFailed, message: "\(name) exited before the prompt was sent")
            }
        } else {
            requestID = "percolator-\(UUID().uuidString.lowercased())"
        }
        let promptID = UUID().uuidString.lowercased()
        self.promptID = promptID
        let turn = TurnRequest(
            text: text, settings: processSettings, requestID: requestID, promptID: promptID, attachments: attachments, preamble: preamble)
        connection.beginTurn(idleCompaction: kind == .idleCompaction)
        do {
            try process.write(connection.prompt(turn))
        } catch {
            // The process would stay alive with the turn claimed and no prompt. Kill it: its exit then ends
            // the turn through the normal crash path (published and reported).
            await process.terminate()
            await reader?.value
            throw ProtocolError(code: .launchFailed, message: "\(name) stopped accepting input: \(error)")
        }
        turnGeneration += 1
        refusedHandler = onRefused
        if answered, let control { watchAnswer(to: requestID, over: control, from: process, turn: turnGeneration) }
        if interruptWhileStarting {
            // Asked for while the prompt was on its way (the flush, its id): the turn now exists to be stopped.
            interruptWhileStarting = false
            sendInterrupt(to: process)
        }
        return true
    }

    /// The provider's name in what the runner says.
    private var name: String { connection.displayName }

    /// How long the pre-turn account check may take; past it the turn goes on.
    static let accountCheckTimeout: Duration = .seconds(10)

    static func signedOutMessage(_ name: String) -> String {
        "\(name) isn't signed in to this account any more; sign in again in Settings."
    }

    /// Asks `process` whether its login still holds (`ProviderConnection.accountCheck`): true only for an answer saying
    /// no one is signed in. No check, a refusal, a timeout or an unreadable answer is false (the turn goes on). Throws
    /// `launchFailed` when the process went meanwhile (its exit already ended the turn) or stopped taking input.
    private func accountSignedOut(on process: ManagedProcess) async throws -> Bool {
        // Nothing at all (no id, no write, no wait) for a provider without a check (Claude).
        guard connection.hasAccountCheck, let control else { return false }
        let requestID = await control.newRequestID()
        guard self.process === process else {
            throw ProtocolError(code: .launchFailed, message: "\(name) exited before the prompt was sent")
        }
        guard let message = connection.accountCheck(requestID: requestID) else { return false }
        do {
            try process.write(message)
        } catch {
            await process.terminate()
            await reader?.value
            throw ProtocolError(code: .launchFailed, message: "\(name) stopped accepting input: \(error)")
        }
        let outcome = await control.await(requestID, timeout: Self.accountCheckTimeout)
        guard self.process === process else {
            throw ProtocolError(code: .launchFailed, message: "\(name) exited before the prompt was sent")
        }
        guard case .success(let answer) = outcome else { return false }
        return connection.accountCheckSaysSignedOut(answer)
    }

    /// Waits for the answer to the prompt `requestID`; an error answer ends that turn (if it still runs) as a failed result,
    /// published and recorded like any other. A timeout only means the answer is late, not that the turn failed, so it is
    /// logged and the turn goes on (its own result ends it). A process that ended meanwhile was handled by its exit. An
    /// interrupt the connection couldn't encode before the answer is sent once it is in.
    private func watchAnswer(to requestID: String, over channel: ControlChannel, from source: ManagedProcess, turn: Int) {
        Task { [weak self] in
            switch await channel.await(requestID) {
            case .success: await self?.promptAnswered(from: source, turn: turn)
            case .failure(let failure):
                if let refused = await self?.promptFailed(failure, from: source, turn: turn) { await refused() }
            }
        }
    }

    /// The provider accepted the prompt, and with it named the turn: an interrupt held back for that is sent now.
    private func promptAnswered(from source: ManagedProcess, turn: Int) {
        guard interruptUnsent, source === process, inTurn, turn == turnGeneration else { return }
        interruptUnsent = false
        sendInterrupt(to: source)
    }

    /// Ends the turn on an error answer; returns the turn's `onRefused` to run then (nil for a timeout or a stale answer).
    private func promptFailed(_ failure: ProviderFailure, from source: ManagedProcess, turn: Int) -> (@Sendable () async -> Void)? {
        guard source === process, inTurn, turn == turnGeneration else { return nil }
        if failure.timedOut {
            Self.logger.info("\(self.name, privacy: .public) didn't answer a prompt in time for \(self.agentID.local, privacy: .public); the turn goes on")
            // The turn may have been named some other way meanwhile (Codex's `turn/started`).
            promptAnswered(from: source, turn: turn)
            return nil
        }
        let refused = refusedHandler
        refusedHandler = nil
        let result = TurnResult(isError: true, subtype: "error", text: failure.message, durationMs: nil, costUSD: nil)
        apply(.event(.turnCompleted(result)), from: source)
        return refused
    }

    private func finishStarting() {
        starting = false
        let waiters = startSettledWaiters
        startSettledWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Asks the provider to stop the current turn. No-op between turns. While a turn is starting (its prompt not yet
    /// written) there is nothing for the provider to stop yet, so the start takes it (`interruptWhileStarting`).
    func interrupt() {
        guard inTurn else { return }
        if wokenTurn == .quiet { wokenInterrupted = true }
        if starting {
            interruptWhileStarting = true
            return
        }
        guard let process else { return }
        sendInterrupt(to: process)
    }

    /// Writes the connection's interrupt; one it can't encode yet (empty) waits for the prompt's answer (`interruptUnsent`).
    private func sendInterrupt(to process: ManagedProcess) {
        let requestID = "percolator-\(UUID().uuidString.lowercased())"
        let message = connection.interrupt(requestID: requestID)
        guard !message.isEmpty else {
            interruptUnsent = true
            return
        }
        // First, or the provider would run what the stopped turn didn't read.
        recallUnread(from: process)
        interruptRequestID = requestID
        try? process.write(message)
    }

    var isInterruptGraceArmed: Bool { interruptGraceTimer != nil }

    /// Output that shows the turn itself still going; a subagent's, tool activity or a limit says nothing about it.
    private static func isTurnOutput(_ event: AgentEvent) -> Bool {
        switch event {
        case .sessionStarted, .blockStarted, .blockDelta: true
        case .userMessage(let message): message.parentToolUseID == nil
        case .messageStarted(let start): start.parentToolUseID == nil
        case .assistantBlocks(let blocks): blocks.parentToolUseID == nil
        default: false
        }
    }

    /// (Re)starts the wait for an acknowledged interrupt's result; the turn's own output restarts it.
    private func armInterruptGrace(on source: ManagedProcess) {
        cancelInterruptGrace()
        let generation = interruptGraceGeneration
        let clock = clock
        interruptGraceTimer = Task { [weak self] in
            do { try await clock.sleep(for: Self.interruptGrace) } catch { return }
            await self?.interruptGraceElapsed(generation: generation, on: source)
        }
    }

    func cancelInterruptGrace() {
        interruptGraceTimer?.cancel()
        interruptGraceTimer = nil
        interruptGraceGeneration += 1
    }

    /// The provider took the interrupt and then said nothing: it has no turn to end (a turn the runner holds open past
    /// the provider's own, #992), so the runner ends it as interrupted. The process stays.
    private func interruptGraceElapsed(generation: Int, on source: ManagedProcess) {
        guard generation == interruptGraceGeneration, source === process, inTurn else { return }
        Self.logger.log("\(self.name, privacy: .public) reported no result after an interrupt for \(self.agentID.local, privacy: .public); ending the turn")
        let abandoned = wokenTurn == nil ? promptID : nil
        // A quiet woken turn the person interrupted ends quiet, as with the result the provider would have sent.
        taskNotificationResult = wokenTurn != nil
        answeredPrompts = abandoned.map { [$0] } ?? []
        abandonedPrompt = nil
        let result = TurnResult(isError: true, subtype: "error_during_execution", text: nil, durationMs: nil, costUSD: nil)
        apply(.event(.turnCompleted(result)), from: source)
        abandonedPrompt = abandoned
    }

    private func armSilenceLimit(on source: ManagedProcess) {
        cancelSilenceLimit()
        let clock = silenceClock
        silenceTimer = Task { [weak self] in
            do { try await clock.sleep(for: Self.silenceLimit) } catch { return }
            await self?.silenceLimitReached(on: source)
        }
    }

    private func cancelSilenceLimit() {
        silenceTimer?.cancel()
        silenceTimer = nil
    }

    /// The process never spoke its protocol (#1642): its turn fails with a reason, and the next prompt launches another.
    private func silenceLimitReached(on source: ManagedProcess) {
        // A line that arrived as the limit passed has cleared the timer.
        guard source === process, silenceTimer != nil else { return }
        // A prompt on its way has no turn to end yet, and the process can't be retired under it: the limit runs again.
        guard !starting else { return armSilenceLimit(on: source) }
        silenceTimer = nil
        let tail = source.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastLine = tail.split(separator: "\n").last.map { " Its last error output: \($0)" } ?? ""
        Self.logger.error("\(self.name, privacy: .public) printed nothing after starting for \(self.agentID.local, privacy: .public); ending it.\(lastLine, privacy: .public)")
        if connection.isAuthFailure(stderr: tail) { enqueue(.authFailed) }
        if inTurn {
            let result = TurnResult(isError: true, subtype: "failed", text: Self.silentMessage(name) + lastLine, durationMs: nil, costUSD: nil)
            apply(.event(.turnCompleted(result)), from: source)
        }
        retireNowIfIdle()
    }

    /// Whether the ending result answers only a turn the runner already ended (`interruptGraceElapsed`). Never one that
    /// ends a woken turn: Claude ran that prompt after all, and this is the only result closing it.
    private var isAbandonedResult: Bool {
        guard wokenTurn == nil, let abandonedPrompt, answeredPrompts.contains(abandonedPrompt) else { return false }
        return promptID == abandonedPrompt || !answersCurrentPrompt
    }

    private var answersCurrentPrompt: Bool { promptID.map(answeredPrompts.contains) ?? false }

    /// A typed message declines what the agent asks (#930): while `requestID` is pending, interrupts the turn, then denies
    /// every pending request (interrupt first, so the agent never carries on from a denial). False, doing nothing, when it
    /// isn't pending.
    func decline(_ requestID: String, message: String) -> Bool {
        guard pending[requestID] != nil, process != nil else { return false }
        interrupt()
        // A write that fails means the process is going: its exit drops what is left.
        for id in pendingOrder { try? answer(id, with: .deny(message: message)) }
        // Told once all are denied: a summary between two denials would announce a request as new (#700, notifications).
        announceAnswers()
        return true
    }

    func respond(to requestID: String, with decision: PermissionDecision) async throws {
        try answer(requestID, with: decision)
        announceAnswers()
    }

    private func answer(_ requestID: String, with decision: PermissionDecision) throws {
        guard let request = pending[requestID], let process else {
            throw ProtocolError(code: .notFound, message: "No pending request \(requestID)")
        }
        do {
            try process.write(connection.respond(requestID: requestID, decision: decision, input: request.input))
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't send the answer to \(name): \(error)")
        }
        pending[requestID] = nil
        pendingOrder.removeAll { $0 == requestID }
        let outcome: PermissionResolution.Outcome = switch decision {
        case .allow: .allowed
        case .deny: .denied
        case .answers: .answered
        }
        hub.publish(.permissionResolved(PermissionResolution(requestID: requestID, outcome: outcome)), for: agentID)
    }

    private func announceAnswers() {
        publishPendingSummary()
        if pending.isEmpty { enqueue(.resumed) }
    }

    /// Tells the owner what the agent now waits on (nil: nothing), before the update that moves the turn's state.
    private func publishPendingSummary() {
        enqueue(.pendingRequest(PendingRequestSummary.make(from: pendingOrder.compactMap { pending[$0] })))
    }

    // MARK: Settings

    /// Live-applies the set fields of `changes` to the running process, one control request each (mid-turn too: Claude
    /// uses them from its next API request), then reads back what Claude runs with and reports it as `.effective`.
    /// Returns true when every request succeeded, or when nothing is running (nothing is sent). On a refusal, a timeout
    /// or an exit it returns false and the process is retired once idle (now, or when the turn ends), so the next prompt
    /// relaunches with the settings as launch flags. A connection without `liveSettings` sends nothing and takes that
    /// same path, except one with `settingsPerTurn`: it sends nothing, keeps the process and reports `changes` as
    /// `.effective`, since the next prompt carries them (`TurnRequest.settings`). That report is optimistic: during a
    /// turn it is said before any prompt carried it, and the provider never confirms it. `changes` holds only set
    /// fields; a field cleared back to the provider's default can't ride on a prompt, so `reconcile` retires the process
    /// for it (`SettingsChange.cleared`) for every connection, this one included.
    func apply(_ changes: AgentSettings) async -> Bool {
        guard !changes.isEmpty, let process, let control else { return true }
        // Before any await: the `init` may arrive while the requests are in flight.
        if inTurn { changedInTurn = changes.over(changedInTurn) }
        if connection.capabilities.settingsPerTurn {
            processSettings = changes.over(processSettings)
            enqueue(.effective(changes))
            await flushReports()
            return true
        }
        guard connection.capabilities.liveSettings else { return retireAfterFailedChange(process) }
        if let model = changes.model, case .failure = await send(.model(model), to: process, over: control) {
            return retireAfterFailedChange(process)
        }
        if let effort = changes.effort, case .failure = await send(.effort(effort), to: process, over: control) {
            return retireAfterFailedChange(process)
        }
        var mode: String?
        if let permissionMode = changes.permissionMode {
            switch await send(.permissionMode(permissionMode), to: process, over: control) {
            case .success(let payload):
                if case .permissionMode(let reported) = connection.parse(payload, for: .setPermissionMode) { mode = reported }
            case .failure: return retireAfterFailedChange(process)
            }
        }
        switch await send(.getSettings, to: process, over: control) {
        case .success(let payload):
            guard process === self.process else { return false }
            // Every request succeeded; a payload that isn't a settings readback only means there is nothing to report as
            // `.effective` (the change itself was accepted), so it is not a failure and the process is kept.
            guard case let .settings(model, effort) = connection.parse(payload, for: .getSettings) else { return true }
            let effective = AgentSettings(model: model, effort: effort, permissionMode: mode)
            if !effective.isEmpty {
                enqueue(.effective(effective))
                // Reported before this returns, so the caller's answer already has what Claude runs with.
                await flushReports()
            }
            return true
        case .failure:
            return retireAfterFailedChange(process)
        }
    }

    /// What a `reconcile` found: whether a process was running, the resolved settings it (or, with none, the last launch
    /// or reconcile) had before, and whether Claude took every change sent (false: one was refused or unanswered, so
    /// the process is retired once idle and only the relaunch has the new values).
    struct Reconciled: Equatable {
        var running: Bool
        var previous: AgentSettings?
        var applied = true
    }

    /// Moves the running process to `target` (resolved): control requests for the fields that changed since its launch or
    /// its last reconcile, and a retirement once idle for a field that went back to the CLI's default. A turn start in
    /// flight is waited for first (until its prompt is written), so a change stored after its launch flags were read still
    /// reaches the process it starts, and its requests always follow the prompt.
    /// `resolve` reads the target (and whatever else the caller needs at that moment) once no start is in flight (nil:
    /// the agent is gone, nothing is done), so a value stored and then replaced while a launch ran is never sent.
    func reconcile<Context: Sendable>(
        resolve: @Sendable () async -> (target: AgentSettings, context: Context)?
    ) async -> (outcome: Reconciled, target: AgentSettings, context: Context)? {
        var resolved: (target: AgentSettings, context: Context)?
        repeat {
            while starting {
                await withCheckedContinuation { startSettledWaiters.append($0) }
            }
            resolved = await resolve()
        } while starting
        guard let resolved else { return nil }
        return (await reconcile(to: resolved.target), resolved.target, resolved.context)
    }

    func reconcile(to target: AgentSettings) async -> Reconciled {
        if starting {
            await withCheckedContinuation { startSettledWaiters.append($0) }
        }
        guard let process, let current = processSettings else {
            let previous = lastSettings
            lastSettings = target
            return Reconciled(running: false, previous: previous)
        }
        processSettings = target
        lastSettings = target
        let change = AgentSettings.changes(from: current, to: target)
        let applied = change.send.isEmpty ? true : await apply(change.send)
        // Only the process the change was for (a newer one launched with the flags).
        if change.cleared { _ = retireAfterFailedChange(process) }
        return Reconciled(running: true, previous: current, applied: applied)
    }

    /// Writes one control request to `target` (on the runner, so requests keep their order) and waits for its answer.
    /// A connection that can't apply `change` live (nil request) fails it without writing anything.
    private func send(
        _ change: ProviderSettingChange, to target: ManagedProcess, over channel: ControlChannel
    ) async -> Result<JSONValue, ProviderFailure> {
        let id = await channel.newRequestID()
        guard target === process else { return .failure(ProviderFailure(message: "\(name) exited")) }
        guard let request = connection.setting(change, requestID: id) else {
            return .failure(ProviderFailure(message: "The provider can't apply this change while it runs"))
        }
        do {
            try target.write(request)
        } catch {
            return .failure(ProviderFailure(message: "Couldn't send the request to \(name): \(error)"))
        }
        return await channel.await(id)
    }

    /// Marks `source` (if it is still the running process) to be retired once idle, retiring it now if it is; returns false.
    private func retireAfterFailedChange(_ source: ManagedProcess) -> Bool {
        guard source === process else { return false }
        retireWhenIdle = true
        retireNowIfIdle()
        return false
    }

    /// Sends a newly spawned process its connection's handshake (Claude: asks for its model catalog and settings), one
    /// step at a time in the connection's order. An awaited request is answered before the next step is written, and its
    /// failure is thrown (the caller fails the launch); any other request's answer arrives whenever, and a refused or
    /// unanswered one changes nothing. Stops early when the process went away meanwhile (a stop, a crash: its exit was
    /// handled, and the turn start sees it).
    private func sendHandshake(_ source: ManagedProcess, over channel: ControlChannel, context: HandshakeContext) async throws {
        let steps = await connection.handshake(context) { await channel.newRequestID() }
        for step in steps {
            guard source === process else { return }
            switch step {
            case .notify(let message):
                try? source.write(message)
            case let .request(request, awaited: false, timeout):
                try? source.write(request.message)
                Task { [weak self] in
                    let outcome = await channel.await(request.requestID, timeout: timeout)
                    await self?.received(outcome, for: request.kind, from: source)
                }
            case let .request(request, awaited: true, timeout):
                guard try await sendAwaited(request, to: source, over: channel, timeout: timeout, fallingBack: false) else { return }
            case let .fallback(first, otherwise, timeout):
                guard try await sendAwaited(first, to: source, over: channel, timeout: timeout, fallingBack: true) else {
                    guard source === process else { return }
                    guard try await sendAwaited(otherwise, to: source, over: channel, timeout: timeout, fallingBack: false) else { return }
                    continue
                }
            }
        }
    }

    /// Writes one awaited handshake request and waits for its answer: true once it is answered and applied, false when
    /// the process went away meanwhile or, with `fallingBack`, when the provider refused it (`ProviderFailure.refused`:
    /// the caller sends its fallback). Any other failure (a timeout, a refusal without a fallback, a refusal that is a
    /// `conflict`: another process holds it, and the fallback would fork it) is thrown.
    private func sendAwaited(
        _ request: HandshakeRequest, to source: ManagedProcess, over channel: ControlChannel, timeout: Duration?, fallingBack: Bool
    ) async throws -> Bool {
        do {
            try source.write(request.message)
        } catch {
            throw ProviderFailure(message: "\(error)")
        }
        let outcome = await channel.await(request.requestID, timeout: timeout)
        guard source === process else { return false }
        if case .failure(let failure) = outcome {
            if fallingBack, failure.refused, !failure.conflict {
                Self.logger.info("\(self.name, privacy: .public) refused a handshake step for \(self.agentID.local, privacy: .public) (\(failure.message, privacy: .public)); falling back")
                return false
            }
            throw failure
        }
        received(outcome, for: request.kind, from: source)
        return true
    }

    private func received(_ outcome: Result<JSONValue, ProviderFailure>, for kind: ProviderRequestKind, from source: ManagedProcess) {
        guard source === process, case .success(let payload) = outcome else { return }
        if kind == .initialize { setTakesDeliveries(connection.takesDeliveries(initialized: payload)) }
        switch connection.parse(payload, for: kind) {
        case let .initialized(models, commands, details, plan, mode):
            if !models.isEmpty { enqueue(.catalog(models)) }
            mergeCommands(commands, from: source)
            if !details.isEmpty { enqueue(.commandDetails(details)) }
            // Every successful answer: one without a plan clears the stored one.
            enqueue(.plan(plan))
            if let mode { enqueue(.effective(AgentSettings(permissionMode: mode))) }
        case let .settings(model, effort):
            let effective = AgentSettings(model: model, effort: effort)
            if !effective.isEmpty { enqueue(.effective(effective)) }
        case .permissionMode(let mode):
            if let mode { enqueue(.effective(AgentSettings(permissionMode: mode))) }
        case let .threadReady(id, model, effort, mode):
            if connection.isValidConversationID(id) { enqueue(.sessionIdentified(id)) }
            let effective = AgentSettings(model: model, effort: effort, permissionMode: mode)
            if !effective.isEmpty { enqueue(.effective(effective)) }
        case .acknowledged:
            break
        }
    }

    /// Adds a report's commands to the running process's list (existing order kept, new names appended) and reports
    /// the list when it changed. The `initialize` answer and the init line can arrive in either order; the project gets
    /// their union either way.
    private func mergeCommands(_ reported: [String], from source: ManagedProcess) {
        guard source === process else { return }
        let union = SlashCommandList.sanitized(processCommands + reported)
        guard union != processCommands else { return }
        processCommands = union
        enqueue(.commands(union))
    }

    /// The process is gone: its pending control requests fail at once, and a pending retirement is moot.
    private func detachControl() {
        cancelSilenceLimit()
        retireWhenIdle = false
        processSettings = nil
        guard let control else { return }
        self.control = nil
        let reason = "\(name) exited"
        Task { await control.failAll(reason) }
    }

    /// Terminates the process (if any), waits for any launch in flight to fail or finish, and returns once
    /// the exit has been handled and reported.
    /// `recordStop: false` (daemon shutdown) publishes no synthetic "stopped" result, so the store never keeps one: the
    /// turn is reconciled as a daemon restart on the next start, which shows its own row.
    func stop(recordStop: Bool = true) async {
        stopGeneration += 1
        cancelIdleTimer()
        while true {
            await retiring?.value
            if let process {
                expectingExit = true
                recordsStop = recordStop
                let reader = self.reader
                await process.terminate()
                await reader?.value
            } else if starting {
                // A launch in flight sees the new generation and fails without spawning.
                await withCheckedContinuation { startSettledWaiters.append($0) }
            } else if retiring == nil {
                break
            }
        }
        await flushReports()
    }

    // MARK: Process lifecycle

    private func spawn(_ launch: SettingsLauncher, generation: Int) async throws {
        while let retiring {
            // The process being retired was idle, so it has nothing to finish: after a short courtesy wait, a prompt that
            // needs its session back escalates the retirement to SIGKILL (cancelling `terminate` skips its grace).
            let expedite = Task {
                try? await Task.sleep(for: Self.retireCourtesy)
                retiring.cancel()
            }
            await retiring.value
            expedite.cancel()
        }
        let stopped = ProtocolError(code: .launchFailed, message: "The agent was stopped while \(name) was starting")
        guard generation == stopGeneration else { throw stopped }
        let plan = try await launch()
        let configuration = plan.configuration
        let settings = plan.settings
        let release = plan.release
        // Nothing may suspend between this check and the spawn, or a stop() could miss the new process.
        guard generation == stopGeneration, process == nil else {
            await release?()
            throw stopped
        }
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, registry: registry)
        } catch {
            await release?()
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(configuration.executable.path): \(error)")
        }
        self.process = process
        outsideTurns = plan.outsideTurns
        outsideTurnsUnreported = false
        processSettings = settings
        lastSettings = settings
        processCommands = []
        connection = makeConnection()
        connection.launched(environment: configuration.environment)
        expectingExit = false
        let channel = ControlChannel(timeout: controlTimeout)
        control = channel
        retireWhenIdle = false
        armSilenceLimit(on: process)
        reader = Task { [weak self] in
            // Race output EOF against the process's exit: a descendant that escaped the group (setsid) can hold
            // stdout open forever. Once the leader is gone, output gets `outputDrainGrace` to finish, then it is dropped.
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await output in process.output {
                        await self?.handle(output, from: process)
                    }
                    return true
                }
                group.addTask {
                    _ = await process.waitForExit()
                    do { try await Task.sleep(for: Self.outputDrainGrace) } catch { return false }
                    return false
                }
                _ = await group.next()
                group.cancelAll()
            }
            let termination = await process.waitForExit()
            // Every process ends here exactly once (retired and abandoned ones too), even with the runner gone.
            await release?()
            await self?.ended(process, with: termination)
        }
        // Before the first prompt, so its answers describe the process the turn runs on.
        let context = HandshakeContext(plan.conversation, settings: settings, workspace: configuration.currentDirectory)
        do {
            try await sendHandshake(process, over: channel, context: context)
        } catch let failure as ProviderFailure {
            await abandon(process)
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(name): \(failure.message)")
        }
    }

    /// A process whose awaited handshake failed: detached first (so its exit reports nothing: the launch failure is
    /// the caller's to report), then ended.
    private func abandon(_ source: ManagedProcess) async {
        guard source === process else { return }
        process = nil
        endDeliveries()
        promptPublished = false
        let reader = self.reader
        self.reader = nil
        detachControl()
        await source.terminate()
        await reader?.value
    }

    /// How long a prompt waits for an idle process's retirement to finish on its own before forcing it.
    static let retireCourtesy: Duration = .milliseconds(500)

    /// How long output may keep arriving after the process exited (a descendant holding stdout open).
    static let outputDrainGrace: Duration = .seconds(2)

    private func handle(_ output: ProcessOutput, from source: ManagedProcess) {
        guard source === process else { return }
        switch output {
        case .oversizedLine(let length):
            hub.publish(.unrecognized(.string("Skipped a \(length)-byte line from \(name)")), for: agentID)
        case .line(let line):
            // Every provider speaks JSON objects; anything else (an interactive screen) is no answer.
            if line.first == UInt8(ascii: "{") { cancelSilenceLimit() }
            for message in connection.decode(line: line) {
                apply(message, from: source)
            }
        }
    }

    private func apply(_ message: ProviderOutput, from source: ManagedProcess) {
        // Never apply output from a process that has been replaced or retired.
        guard source === process else { return }
        // Still talking: an interrupted turn may be winding down.
        if case .event(let event) = message, interruptGraceTimer != nil, Self.isTurnOutput(event) { armInterruptGrace(on: source) }
        if case .event(let event) = message, awaitsUnreadTurn, Self.isTurnOutput(event) { armUnreadTurnGrace() }
        switch message {
        case .event(.turnCompleted) where isAbandonedResult:
            abandonedPrompt = nil
            answeredPrompts = []
            taskNotificationResult = false
        case .event(.turnCompleted) where inTurn && wokenTurn == nil && taskNotificationResult && !answersCurrentPrompt:
            // A task notification Claude queued ahead of the prompt (#757: a relaunched process reporting a background
            // command the last one left running) ran as a turn of its own. Its result isn't the prompt's, which follows.
            taskNotificationResult = false
            answeredPrompts = []
            cancelInterruptGrace()
            Self.logger.log("\(self.name, privacy: .public) ran a task notification ahead of the prompt for \(self.agentID.local, privacy: .public); the turn goes on")
        case .event(var event):
            if let annotation = agentCompaction, case .notice(var notice) = event, notice.level == .info, notice.id != nil,
               AgentCompactionAnnotation.isCompactionNotice(notice.text) {
                notice.text = annotation.annotated(notice.text)
                event = .notice(notice)
                agentCompaction = nil
            }
            // A housekeeping turn shows no result row; its compaction notice (the first notice with an id) is logged at its end.
            if silentTurn, case .turnCompleted = event {} else { hub.publish(stamped(event), for: agentID) }
            if silentTurn, silentNotice == nil, case let .notice(notice) = event, notice.id != nil { silentNotice = notice }
            if case .assistantBlocks(let blocks) = event { recordCommandCalls(blocks, from: source) }
            if case .toolResult(let result) = event, commandLogOwner === source { commandLog.end(result.toolUseID, at: now()) }
            switch event {
            case .sessionStarted(let info):
                if connection.isValidConversationID(info.conversationID) { enqueue(.sessionIdentified(info.conversationID)) }
                // A provider that reports an effort here reports the one the turn runs with (Codex: the effort its
                // `turn/start` sent, over the thread's default); Claude's init line carries none.
                var reported = AgentSettings(model: info.model, effort: info.effort, permissionMode: info.permissionMode)
                if inTurn {
                    if changedInTurn.model != nil { reported.model = nil }
                    if changedInTurn.effort != nil { reported.effort = nil }
                    if changedInTurn.permissionMode != nil { reported.permissionMode = nil }
                }
                if !reported.isEmpty { enqueue(.effective(reported)) }
                mergeCommands(info.slashCommands, from: source)
                // Claude starts every turn with an `init`; one while nothing was sent is a turn a background task woke it for.
                // A provider without background tasks (Codex) starts none on its own.
                if !inTurn, !starting, connection.capabilities.backgroundTasks { beginWokenTurn() }
            case .limitReached(let limit):
                enqueue(.limitReached(limit))
            case .turnCompleted(let result):
                if silentTurn { logSilentTurn(result) }
                if result.isError, let text = result.text, connection.isAuthFailure(resultText: text) { enqueue(.authFailed) }
                // The conversation drops pending requests at the end of a turn; so does the runner.
                let hadPending = !pending.isEmpty
                pending.removeAll()
                pendingOrder.removeAll()
                publishTasks(tasks.endTurn(at: now()))
                interruptUnsent = false
                cancelInterruptGrace()
                // An answer to this turn's interrupt read from here on says nothing about the next turn.
                interruptRequestID = nil
                if let abandonedPrompt, answeredPrompts.contains(abandonedPrompt) { self.abandonedPrompt = nil }
                answeredPrompts = []
                changedInTurn = AgentSettings()
                // Without a turn to end, nothing else clears the owner's summary.
                if hadPending, !inTurn { enqueue(.pendingRequest(nil)) }
                // A running task's progress (or the person's own interrupt of it): nothing the person needs to hear about.
                // Nor is a turn the provider ran before the one it owes unread messages (#1512).
                let quiet = (wokenTurn == .quiet && taskNotificationResult && !taskEndedSinceTurn && (!result.isError || wokenInterrupted))
                    || (awaitsUnreadTurn && !result.isError)
                taskEndedSinceTurn = false
                defer { endWokenTurn() }
                guard inTurn else { return }
                inTurn = false
                let runsUnread = !unread.isEmpty && connection.runsUnreadDeliveries
                if !runsUnread { returnUnread(paused: false) }
                enqueue(quiet ? .quietTurnEnded : .turnEnded(succeeded: !result.isError))
                if runsUnread {
                    awaitUnreadTurn()
                    // What stopped this turn may stop that one: asked back, unless the provider was faster.
                    if result.isError { recallUnread(from: source) }
                    return
                }
                scheduleIdleTimer()
                if silentTurn {
                    // Housekeeping done: the process (and its MCP server) has no reason to stay for the idle timeout.
                    endSilentTurn()
                    retireNowIfIdle()
                }
                // A settings change failed during the turn.
                if retireWhenIdle { retireNowIfIdle() }
            default:
                break
            }
        case let .permission(request, fullInput):
            // Nobody watches a housekeeping turn: a request would wait forever, so the turn is stopped instead.
            if silentTurn {
                sendInterrupt(to: source)
                return
            }
            // The turn now waits on the person, however long that takes.
            cancelInterruptGrace()
            hub.publish(.permissionRequested(request), for: agentID)
            // Answers echo the provider's original input, not the capped copy clients saw.
            var original = request
            original.input = fullInput
            if pending[request.id] == nil { pendingOrder.append(request.id) }
            pending[request.id] = original
            publishPendingSummary()
            enqueue(.waitingForUser)
            // A prompt waiting for a woken turn doesn't wait on the person too (`startTurn`).
            releaseWokenTurnWaiters()
        case let .unsupportedControlRequest(id, subtype):
            try? source.write(connection.rejectUnsupported(requestID: id, message: "Percolator doesn't handle \(subtype) requests"))
        case .controlCancelled(let requestID):
            guard pending.removeValue(forKey: requestID) != nil else { return }
            pendingOrder.removeAll { $0 == requestID }
            publishPendingSummary()
            hub.publish(.permissionResolved(PermissionResolution(requestID: requestID, outcome: .cancelled)), for: agentID)
            if pending.isEmpty, inTurn { enqueue(.resumed) }
        case let .task(signal):
            applyTaskChange { tasks.apply(signal, at: now()) }
        case let .liveTasks(live):
            applyTaskChange { tasks.reconcile(live: live, at: now()) }
        case .taskNotificationTurn:
            taskNotificationResult = true
        case .answeredPrompts(let prompts):
            answeredPrompts = prompts
        case .deliveryRead(let promptID):
            deliveryRead(promptID)
        case .quickReply(let reply):
            deliveryReplied(reply)
        case .modelUnavailable:
            // Nobody sees a housekeeping turn: its refusal comes back on the person's next turn.
            if !silentTurn { enqueue(.modelUnavailable(ran: lastSettings?.model)) }
        case .contextUsage(let used):
            enqueue(.contextUsage(used))
        case .cacheTTL(let seconds):
            turnCacheTTL = seconds
            enqueue(.cacheTTL(seconds))
        case let .contextWindow(window, model):
            enqueue(.contextWindow(window, model: model))
        case let .usageWindows(fiveHour, sevenDay):
            enqueue(.usageWindows(fiveHour: fiveHour, sevenDay: sevenDay))
        case let .controlResponse(requestID, result):
            if requestID == interruptRequestID, case .success(let answer) = result, inTurn, pending.isEmpty,
               !connection.stillQueued(afterInterrupt: answer).contains(where: { $0 == promptID }) {
                armInterruptGrace(on: source)
            }
            // Here, in the order of the provider's output: the control channel's waiters resume whenever.
            settleDelivery(requestID, result)
            guard let control else { return }
            Task { await control.resolve(requestID, result) }
        }
    }

    /// Every task the book says changed goes to the conversation's followers; a changed running count goes to the owner.
    private func publishTasks(_ changed: [AgentTask]) {
        for task in changed { hub.publish(.taskUpdated(task), for: agentID) }
        guard !changed.isEmpty else { return }
        let running = tasks.tasks.count(where: \.isRunning)
        guard running != reportedRunning else { return }
        reportedRunning = running
        enqueue(.runningTasks(running))
    }

    /// Asks Claude to stop a task (`ProviderConnection.stopTask(id:)`). The task is `stopped` only when Claude's `task_updated` says so.
    func stopTask(_ taskID: String) throws {
        guard let process else {
            throw ProtocolError(code: .invalidRequest, message: "The agent isn't running, so task \(taskID) can't be stopped")
        }
        do {
            try process.write(connection.stopTask(id: taskID))
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't send the stop request to \(name): \(error)")
        }
    }

    /// `event` with a turn result stamped (#869): when it ended (`now`) and the cache TTL the turn's replies reported, which
    /// the store keeps for idle compaction to re-arm from at startup. Other events as they are.
    private func stamped(_ event: AgentEvent) -> AgentEvent {
        guard case .turnCompleted(var result) = event else { return event }
        result.endedAt = now()
        result.cacheTTL = turnCacheTTL
        return .turnCompleted(result)
    }

    /// A housekeeping turn's end: its compaction notice was published live (the store keeps it), never its result. A
    /// failed one is only logged (#449: no row, no retry). Every outcome is logged at the default level, which macOS keeps
    /// (#757: an `info` line is gone by the time anyone asks why a session wasn't compacted).
    private func logSilentTurn(_ result: TurnResult) {
        let agent = agentID.local
        if result.isError {
            Self.logger.log("idle compaction of \(agent, privacy: .public) failed: \(result.text ?? result.subtype, privacy: .public)")
        } else if let notice = silentNotice {
            Self.logger.log("idle compaction of \(agent, privacy: .public) done: \(notice.text, privacy: .public)")
        } else {
            Self.logger.log("idle compaction of \(agent, privacy: .public) ended without compacting")
        }
    }

    /// Ends the housekeeping turn, if one runs: `.housekeeping(false)` follows everything it reported.
    private func endSilentTurn() {
        guard silentTurn else { return }
        // Its result isn't published, so nothing else writes the notice it left to the store (#869).
        hub.flushRecorded(agentID)
        silentTurn = false
        silentNotice = nil
        enqueue(.housekeeping(false))
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    private func ended(_ source: ManagedProcess, with termination: Termination) {
        // A retired process was already detached from the runner.
        guard source === process else { return }
        process = nil
        reader = nil
        detachControl()
        cancelIdleTimer()
        cancelInterruptGrace()
        endDeliveries()
        answeredPrompts = []
        abandonedPrompt = nil
        publishTasks(tasks.endProcess(at: now()))
        // A housekeeping turn ending with its process leaves no stop or exit row (#449: a failure is only logged); its
        // `.housekeeping(false)` follows the exit below.
        let silent = silentTurn
        defer { endSilentTurn() }
        if silent { Self.logger.log("idle compaction of \(self.agentID.local, privacy: .public) ended with its process") }
        let wasInTurn = inTurn
        inTurn = false
        endWokenTurn()
        interruptUnsent = false
        // In a turn whose prompt wasn't published yet: the start's launch, which has no turn to end.
        let launching = wasInTurn && !promptPublished
        promptPublished = false
        let hadPending = !pending.isEmpty
        pending.removeAll()
        pendingOrder.removeAll()
        if expectingExit {
            expectingExit = false
            let publishesStop = recordsStop
            recordsStop = true
            if (wasInTurn && !launching) || hadPending, !silent {
                // Clients would otherwise keep a half-streamed message and permission prompts nobody can answer.
                // The conversation drops pending requests on a turn result, like at the end of any turn.
                publishUnfinished(stopped: true)
                if publishesStop {
                    let stopped = TurnResult(isError: true, subtype: "stopped", text: "Stopped by Percolator", durationMs: nil, costUSD: nil)
                    hub.publish(stamped(.turnCompleted(stopped)), for: agentID)
                }
            }
            enqueue(.exited(nil))
            return
        }
        guard wasInTurn || termination != .exited(0) else {
            enqueue(.exited(nil))
            return
        }
        let tail = source.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if connection.isAuthFailure(stderr: tail) { enqueue(.authFailed) }
        let summary = switch termination {
        case .exited(let code): "\(name) exited with status \(code)"
        case .signaled(let signal): "\(name) was killed by signal \(signal)"
        }
        let lastLine = tail.split(separator: "\n").last.map { ": \($0)" } ?? ""
        if launching {
            // Ended during the handshake (an awaited step, say): the launch failed, before anything reached the hub.
            let failure = ProtocolError(code: .launchFailed, message: "Couldn't start \(name): \(summary)\(lastLine)")
            startFailure = failure
            enqueue(.exited(AgentExit(reason: .launchFailed, message: failure.message, at: now())))
            return
        }
        let detail = tail.isEmpty ? nil : String(tail.suffix(2000))
        let exit = switch termination {
        case .exited(let code): ProcessExit(status: code, signaled: false, message: detail)
        case .signaled(let signal): ProcessExit(status: signal, signaled: true, message: detail)
        }
        if !silent {
            if wasInTurn { publishUnfinished(stopped: false) }
            hub.publish(.processExited(exit), for: agentID)
        }
        enqueue(.exited(AgentExit(reason: .crashed, message: summary + lastLine, at: now())))
    }

    /// Publishes what the ended process's turn left open (`ProviderConnection.processEnded`), ahead of its end.
    private func publishUnfinished(stopped: Bool) {
        for event in connection.processEnded(stopped: stopped) { hub.publish(event, for: agentID) }
    }

    private var retiringID: UUID?

    private func finishRetiring(_ id: UUID) {
        guard retiringID == id else { return }
        retiringID = nil
        retiring = nil
        enqueue(.exited(nil))
    }
}

// The idle timer, retirement and woken turns, beside the actor body to keep it short (same file: they reach its private state).
extension AgentRunner {
    /// A turn the agent started on its own: `quiet` shows nothing yet (`.quietTurnStarted`), `shown` reported `.turnStarted`.
    enum WokenTurn: Sendable { case quiet, shown }

    func cancelIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        timerGeneration += 1
    }

    func scheduleIdleTimer() {
        cancelIdleTimer()
        let timeout = idleTimeout
        let generation = timerGeneration
        let clock = idleClock
        idleTimer = Task { [weak self] in
            do {
                try await clock.sleep(for: timeout)
            } catch {
                return
            }
            await self?.retireIfIdle(generation: generation)
        }
    }

    /// A turn the idle agent started on its own (#484): held like a prompted one (prompts queue, the idle timer waits, a
    /// crash is a crash), shown from its start only when a task ended before it; else quiet until its end decides.
    private func beginWokenTurn() {
        // Its reply goes on from the old context, so a restart can no longer bring the outside turns back.
        if hasOutsideTurns() { reportOutsideTurns(restarting: false) }
        inTurn = true
        wokenTurn = taskEndedSinceTurn ? .shown : .quiet
        promptPublished = true
        interruptUnsent = false
        turnCacheTTL = nil
        cancelIdleTimer()
        cancelInterruptGrace()
        if wokenTurn == .shown { enqueue(.selfStarted) }
        enqueue(wokenTurn == .shown ? .turnStarted : .quietTurnStarted)
    }

    /// Forgets the woken turn (its end, or its process's) and lets the prompts that waited for it go.
    private func endWokenTurn() {
        wokenTurn = nil
        wokenInterrupted = false
        taskNotificationResult = false
        releaseWokenTurnWaiters()
    }

    private func releaseWokenTurnWaiters() {
        let waiters = wokenTurnWaiters
        wokenTurnWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// Applies a task change; one that stops a background task makes the next turn the agent wakes for news (#484). A
    /// foreground task (a subagent the turn waits on) ending is part of its turn.
    private func applyTaskChange(_ change: () -> [AgentTask]) {
        let running = tasks.runningBackgroundKeys
        publishTasks(change())
        if !running.subtracting(tasks.runningBackgroundKeys).isEmpty { taskEndedSinceTurn = true }
    }

    /// Ends an idle process; the next prompt launches a new one that resumes the session.
    private func retireIfIdle(generation: Int) {
        guard !Task.isCancelled, generation == timerGeneration else { return }
        retireNowIfIdle()
    }

    /// Whether the running process's conversation went on elsewhere (#999) and the person doesn't know yet.
    private func hasOutsideTurns() -> Bool {
        if process != nil, outsideTurns?.sawOutsideTurns() == true { outsideTurnsUnreported = true }
        return process != nil && outsideTurnsUnreported
    }

    /// Before a prompt: the process is retired, so the prompt launches one that resumes with those turns. One with a
    /// running task stays, and the person is told it doesn't have them.
    private func retireOutdated() {
        let restarts = !tasks.hasRunning
        reportOutsideTurns(restarting: restarts)
        if restarts { retireNowIfIdle() }
    }

    private func reportOutsideTurns(restarting: Bool) {
        outsideTurnsUnreported = false
        hub.publish(.notice(AgentNotice(
            level: restarting ? .info : .warning, text: restarting ? Self.outsideTurnsNotice : Self.outsideTurnsMissedNotice,
            sentAt: now()
        )), for: agentID)
    }

    /// Ends the process now unless a turn is running or starting. A running task is work the person asked for: the
    /// process stays until it ends (the idle timer tries again).
    private func retireNowIfIdle() {
        guard !inTurn, !starting, retiring == nil, let process else { return }
        if tasks.hasRunning {
            scheduleIdleTimer()
            return
        }
        cancelIdleTimer()
        self.process = nil
        reader = nil
        endDeliveries()
        pending.removeAll()
        pendingOrder.removeAll()
        detachControl()
        let id = UUID()
        retiringID = id
        let grace = retirementGrace
        retiring = Task { [weak self] in
            await process.terminate(grace: grace)
            await self?.finishRetiring(id)
        }
    }
}

// What `AgentRunner+Delivery` needs of the turn's private state (same file).
extension AgentRunner {
    /// Whether a message can go into the running turn now: a person's turn (never housekeeping, an agent-requested
    /// compaction or a turn that shows nothing yet), its prompt sent and no interrupt under way. The provider's own turn
    /// for unread messages takes more of them.
    var canDeliver: Bool {
        guard inTurn, !starting, takesDeliveries, !silentTurn, process?.termination == nil, process != nil else { return false }
        guard interruptRequestID == nil, !interruptUnsent, wokenTurn != .quiet else { return false }
        return wokenTurn != nil || turnOrigin == nil
    }

    /// Claims the turn the provider starts for unread messages, before anything else can start one.
    func claimUnreadTurn(first promptID: String) {
        inTurn = true
        promptPublished = true
        turnOrigin = nil
        turnCacheTTL = nil
        refusedHandler = nil
        turnGeneration += 1
        self.promptID = promptID
        connection.beginTurn(idleCompaction: false)
    }

    /// No message is left for the claimed turn, so none comes.
    func releaseUnreadTurn() {
        inTurn = false
        interruptRequestID = nil
        cancelInterruptGrace()
        enqueue(.quietTurnEnded)
        scheduleIdleTimer()
        if retireWhenIdle { retireNowIfIdle() }
    }

    func setTurnPrompt(_ promptID: String) { self.promptID = promptID }

    var controlChannel: ControlChannel? { control }
    var conversations: ConversationHub { hub }
    var agent: AgentID { agentID }
    var deliveryClock: any Clock<Duration> { clock }
    func timestamp() -> Date { now() }
    func waitForReports() async { await flushReports() }
}

extension AgentRunner {
    var isInTurn: Bool { inTurn }
    /// `startTurn` calls waiting for a woken turn to end (for tests).
    var promptsWaitingForWokenTurn: Int { wokenTurnWaiters.count }
    var isBusy: Bool { inTurn || !pending.isEmpty }
    var hasPendingRequest: Bool { !pending.isEmpty }

    /// What a drain (#494) waits for in this runner: a housekeeping turn, a turn actively running, or nothing (no turn, or
    /// one waiting on the person: the restart drops the request and the continuation asks again).
    var drainBlocker: DrainBlocker.Kind? {
        guard inTurn else { return nil }
        if silentTurn { return .housekeeping }
        return pending.isEmpty ? .turn : nil
    }
}
