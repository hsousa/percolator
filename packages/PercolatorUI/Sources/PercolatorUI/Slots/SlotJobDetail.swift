import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a job's window shows (#707, ADR 0013), from its `SlotTimeline`: header, status, durations, test progress,
/// the events worth a row, the hang/stall report and the notices for every blank or error state. Pure. Once the run
/// ended everything is computed from the timeline alone (never `now`): the window freezes on the final state.
public struct SlotJobDetail: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// No snapshot yet.
        case loading
        /// No timeline (an older xcslot, pruned) or a malformed id: the message says which.
        case unavailable(String)
        /// Queued, not admitted yet: only events.
        case waiting
        case running
        /// Ended with xcslot's status.
        case exited(Int32)
        /// Ended with no exit recorded (yielded the device, ran unqueued, holder gone); the reason when one is known.
        case endedWithoutExit(String?)
    }

    public enum Notice: Hashable, Sendable {
        /// Waiting for a slot: no output yet.
        case waiting
        /// It fits, but the xcslot memory gate holds it at this pressure (#696): no output yet.
        case waitingForMemory(SlotMemoryPressure)
        /// Its build folder is held (#815); `holder` = the holding job, nil when the queue doesn't list it; `running` as
        /// `SlotWaitReason.folder`'s.
        case waitingForFolder(holder: String?, running: Bool)
        /// Terminal or watchdog-off run: xcslot keeps no output.
        case outputNotCaptured
        /// The connection dropped; the content is the last one seen.
        case connectionLost
        /// Output lines are missing before or between the shown ones.
        case linesSkipped
    }

    public struct TestProgress: Equatable, Sendable {
        public var passed = 0
        public var failed = 0
        public var skipped = 0
        /// Started with no result yet, in start order (empty once the run ended).
        public var running: [String] = []
        public var failedNames: [String] = []
        public var isEmpty: Bool { passed == 0 && failed == 0 && skipped == 0 && running.isEmpty }
    }

    /// A hang or stall report xcslot wrote (the newest).
    public struct Report: Equatable, Sendable {
        public enum Kind: String, Sendable { case hang, stall }
        public let kind: Kind
        public let path: String
        public let message: String?
    }

    /// One row of the events list (test events other than failures are counted, not listed).
    public struct Row: Equatable, Sendable, Identifiable {
        /// The event's index in the timeline.
        public let id: Int
        public let at: Date
        public let symbol: String
        public let text: String
        public let isAlert: Bool
    }

    public let jobID: String
    public let status: Status
    /// While `.waiting`: why, from the queue snapshot (`SlotWaitReason.of`), else nil.
    public let waitReason: SlotWaitReason?
    /// The label, else the command, else the job id.
    public let title: String
    public let poolTag: String?
    /// `×N` when the job takes more than one slot.
    public let multiplier: String?
    /// `project · worktree folder` (`SlotJobPresentation.place`), nil without meta.
    public let location: String?
    /// Time queued before admission (to now while waiting).
    public let waited: String?
    /// Time since admission (to now while running; xcslot's own count once it exited).
    public let ran: String?
    public let tests: TestProgress
    public let rows: [Row]
    public let report: Report?
    public let notices: [Notice]
    /// The enclosing run's job id (`<pool>:<seq>`), when nested.
    public let parentJobID: String?

    public var isEnded: Bool {
        switch status {
        case .exited, .endedWithoutExit: true
        default: false
        }
    }

    public init(
        jobID: String, phase: SlotTimeline.Phase, meta: SlotTimelineMeta?, events: [SlotTimelineEvent], linesSkipped: Bool,
        exit: Int32?, now: Date, waitReason: SlotWaitReason? = nil, sessionName: (SessionID) -> String? = { _ in nil }
    ) {
        self.jobID = jobID
        title = Self.title(jobID: jobID, meta: meta)
        poolTag = meta.map { SlotPoolPresentation.displayName(forPool: $0.pool) }
        multiplier = meta.flatMap { $0.weight > 1 ? "×\($0.weight)" : nil }
        location = meta.flatMap { Self.location($0, sessionName: sessionName) }
        parentJobID = meta?.parent.flatMap(SlotTimelineID.jobID(timelineID:))

        let admitted = events.first { $0.kind == "admitted" }
        let exitEvent = events.last { $0.kind == "exit" }
        let ended = phase == .ended
        let hasContent = meta != nil || !events.isEmpty
        switch phase {
        case .loading:
            status = .loading
        case .unavailable(let message):
            status = .unavailable(message)
        case .reconnecting where !hasContent:
            status = .loading
        case .ended:
            if let code = exit ?? exitEvent?.exit {
                status = .exited(code)
            } else {
                status = .endedWithoutExit(Self.endReason(events))
            }
        case .live, .reconnecting:
            status = admitted == nil ? .waiting : .running
        }
        self.waitReason = status == .waiting ? waitReason : nil

        // Frozen once ended: the end is the exit event, else the last thing written.
        let end = ended ? (exitEvent?.at ?? events.last?.at) : nil
        let enqueued = meta?.enqueuedAt ?? events.first { $0.kind == "queued" }?.at
        if let enqueued, Self.showsContent(phase) {
            let until = admitted?.at ?? end ?? now
            waited = Self.duration(until.timeIntervalSince(enqueued))
        } else {
            waited = nil
        }
        if let admitted, Self.showsContent(phase) {
            if let seconds = exitEvent?.seconds {
                ran = Self.duration(seconds)
            } else {
                ran = Self.duration((end ?? now).timeIntervalSince(admitted.at))
            }
        } else {
            ran = nil
        }

        tests = Self.progress(events, ended: ended)
        rows = events.enumerated().compactMap { Self.row($0.offset, $0.element) }
        report = events.last { ($0.kind == "hang" || $0.kind == "stall") && !($0.path ?? "").isEmpty }.map {
            Report(kind: $0.kind == "hang" ? .hang : .stall, path: $0.path ?? "", message: $0.message)
        }

        var notices: [Notice] = []
        if Self.showsContent(phase) {
            if phase == .reconnecting { notices.append(.connectionLost) }
            if status == .waiting { notices.append(Self.waitingNotice(self.waitReason)) }
            if admitted?.output == "notCaptured" { notices.append(.outputNotCaptured) }
            if linesSkipped { notices.append(.linesSkipped) }
        }
        self.notices = notices
    }

    /// The label, else the command, else the job id.
    public static func title(jobID: String, meta: SlotTimelineMeta?) -> String {
        [meta?.label, meta?.command].compactMap(\.self).first { !$0.isEmpty } ?? jobID
    }

    static func waitingNotice(_ reason: SlotWaitReason?) -> Notice {
        switch reason {
        case .memory(let level)?: .waitingForMemory(level)
        case .folder(let holder, let running)?: .waitingForFolder(holder: holder, running: running)
        case nil: .waiting
        }
    }

    public var statusText: String {
        switch waitReason {
        case .memory(.warn)?: String(localized: "Waiting for memory (pressure warn)", bundle: #bundle)
        case .memory(.critical)?: String(localized: "Waiting for memory (pressure critical)", bundle: #bundle)
        case .folder?: String(localized: "Waiting for its build folder", bundle: #bundle)
        case nil: Self.statusText(status)
        }
    }

    /// The status glyph's override while a reason holds the job (folder, memory).
    public var waitSymbol: String? { waitReason?.symbol }

    public static func statusText(_ status: Status) -> String {
        switch status {
        case .loading: String(localized: "Loading…", bundle: #bundle)
        case .unavailable(let message): String(localized: "No timeline: \(message)", bundle: #bundle)
        case .waiting: String(localized: "Waiting for a slot", bundle: #bundle)
        case .running: String(localized: "Running", bundle: #bundle)
        case .exited(0): String(localized: "Succeeded", bundle: #bundle)
        case .exited(let code): String(localized: "Failed · exit \(code)", bundle: #bundle)
        case .endedWithoutExit(let reason?): String(localized: "Ended · \(reason)", bundle: #bundle)
        case .endedWithoutExit(nil): String(localized: "Ended · no exit recorded", bundle: #bundle)
        }
    }

    /// `12s`, `4m 05s`, `1h 02m`.
    public static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0s" }
        let total = Int(min(seconds, Double(Int32.max)))
        if total < 60 { return "\(total)s" }
        if total < 3_600 { return "\(total / 60)m " + String(format: "%02ds", total % 60) }
        return "\(total / 3_600)h " + String(format: "%02dm", total % 3_600 / 60)
    }

    private static func showsContent(_ phase: SlotTimeline.Phase) -> Bool {
        switch phase {
        case .live, .ended, .reconnecting: true
        case .loading, .unavailable: false
        }
    }

    private static func location(_ meta: SlotTimelineMeta, sessionName: (SessionID) -> String?) -> String? {
        let parts = SlotJobPresentation.place(
            project: meta.project, worktree: meta.worktree, mergeQueue: meta.mergeQueue,
            sessionName: meta.mergeQueue?.sessionID.flatMap(sessionName))
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Why a run ended without an exit event: the yield, give-up or unqueue that ended it; nil when the writer just went.
    private static func endReason(_ events: [SlotTimelineEvent]) -> String? {
        guard let last = events.last(where: { ["yielded", "gaveUp", "unqueued"].contains($0.kind) }) else { return nil }
        return last.message ?? defaultText(last.kind)
    }

    private static func progress(_ events: [SlotTimelineEvent], ended: Bool) -> TestProgress {
        var progress = TestProgress()
        for event in events where event.kind == "test" && event.suite != true {
            guard let name = event.name else { continue }
            switch event.result {
            case "started":
                progress.running.append(name)
                continue
            case "passed": progress.passed += 1
            case "failed":
                progress.failed += 1
                progress.failedNames.append(name)
            case "skipped": progress.skipped += 1
            default: continue
            }
            if let index = progress.running.firstIndex(of: name) { progress.running.remove(at: index) }
        }
        if ended { progress.running = [] }
        return progress
    }

    private static func defaultText(_ kind: String) -> String? {
        switch kind {
        case "yielded": String(localized: "Yielded the device", bundle: #bundle)
        case "gaveUp": String(localized: "Gave up waiting", bundle: #bundle)
        case "unqueued": String(localized: "Ran unqueued", bundle: #bundle)
        default: nil
        }
    }

    private static func row(_ index: Int, _ event: SlotTimelineEvent) -> Row? {
        func make(_ symbol: String, _ text: String, alert: Bool = false) -> Row {
            Row(id: index, at: event.at, symbol: symbol, text: text, isAlert: alert)
        }
        func with(_ base: String) -> String {
            guard let message = event.message, !message.isEmpty else { return base }
            return "\(base): \(message)"
        }
        switch event.kind {
        case "queued": return make("tray.and.arrow.down", String(localized: "Queued", bundle: #bundle))
        case "wait": return make("hourglass", event.message ?? String(localized: "Waiting", bundle: #bundle))
        case "admitted": return make("play.circle", String(localized: "Admitted", bundle: #bundle))
        case "yielded", "unqueued": return make("arrow.uturn.left", event.message ?? defaultText(event.kind) ?? event.kind)
        case "gaveUp": return make("xmark.octagon", event.message ?? defaultText(event.kind) ?? event.kind, alert: true)
        case "test":
            guard event.suite != true, event.result == "failed", let name = event.name else { return nil }
            return make("xmark.circle", String(localized: "Failed \(name)", bundle: #bundle), alert: true)
        case "timeLimit": return make("timer", String(localized: "Time limit exceeded", bundle: #bundle), alert: true)
        case "stall": return make("tortoise", with(String(localized: "Stalled", bundle: #bundle)), alert: true)
        case "hang": return make("exclamationmark.triangle", with(String(localized: "Hung", bundle: #bundle)), alert: true)
        case "truncated":
            return make("scissors", event.message ?? String(localized: "Some events or output were dropped", bundle: #bundle))
        case "exit":
            guard let code = event.exit else { return make("stop.circle", String(localized: "Exited", bundle: #bundle)) }
            return make(code == 0 ? "checkmark.circle" : "xmark.circle", String(localized: "Exited \(code)", bundle: #bundle), alert: code != 0)
        default: return make("circle", with(event.kind))
        }
    }
}

/// The CPU/memory line over a job's samples: the latest values and the peak footprint. Pure; numbers in POSIX format.
public struct SlotSampleSummary: Equatable, Sendable {
    /// Percent of one core, `234%`.
    public let cpu: String
    public let memory: String
    public let peakMemory: String
    public let processes: Int

    /// Nil without samples.
    public init?(samples: [SlotTimelineSample]) {
        guard let last = samples.last else { return nil }
        cpu = Self.percent(last.cpuPercent)
        memory = Self.bytes(last.footprintBytes)
        peakMemory = Self.bytes(samples.map(\.footprintBytes).max() ?? 0)
        processes = last.processes
    }

    /// `CPU 3% · Memory 2.9 GB (peak 3.4 GB) · 214 processes`.
    public var line: String {
        String(localized: "CPU \(cpu) · Memory \(memory) (peak \(peakMemory)) · \(processes) processes", bundle: #bundle)
    }

    /// `512 MB`, `3.1 GB` (decimal units, like Activity Monitor).
    public static func bytes(_ value: UInt64) -> String {
        if value >= 1_000_000_000 { return String(format: "%.1f GB", Double(value) / 1_000_000_000) }
        return "\(value / 1_000_000) MB"
    }

    public static func percent(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0%" }
        return "\(Int(min(value, 100_000).rounded()))%"
    }
}

/// Timeline ids (`<pool>-<seq>-<pid>`, a `live/` dir and `meta.parent`) against job ids (`<pool>:<seq>`). Pure.
public enum SlotTimelineID {
    /// Longer ids are no id xcslot writes.
    public static let maxLength = 256

    /// `meta`'s own timeline id.
    public static func timelineID(_ meta: SlotTimelineMeta) -> String { "\(meta.pool)-\(meta.seq)-\(meta.pid)" }

    /// The job id of timeline `id`; nil unless it is `<pool>-<seq>-<pid>` with digits for seq and pid (the pool may hold `-`).
    public static func jobID(timelineID id: String) -> String? {
        guard id.count <= maxLength else { return nil }
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let pid = parts[parts.count - 1], seq = parts[parts.count - 2]
        let pool = parts.dropLast(2).joined(separator: "-")
        guard isDigits(seq), isDigits(pid), UInt64(seq) != nil, Int32(pid) != nil, !pool.isEmpty,
              pool.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") })
        else { return nil }
        return "\(pool):\(seq)"
    }

    /// The runs nested in `meta`'s run, as `slots.timelines` lists them (newest first).
    public static func children(of meta: SlotTimelineMeta, in runs: [SlotTimelineSummary]) -> [SlotTimelineSummary] {
        let own = timelineID(meta)
        return runs.filter { $0.parent == own }
    }

    private static func isDigits(_ part: Substring) -> Bool {
        !part.isEmpty && part.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
    }
}

extension SlotJobDetail.Notice {
    /// What the job window and popover say for this notice.
    public var text: String {
        switch self {
        case .waiting: String(localized: "Waiting for a slot: output starts once it runs.", bundle: #bundle)
        case .waitingForMemory: String(
            localized: "Waiting for memory: it fits, but the Mac is under memory pressure, so it runs once that eases or the pool empties.",
            bundle: #bundle)
        case .waitingForFolder(let holder?, true): String(
            localized: "Waiting for its build folder: \(holder) builds in it, and a folder takes one build at a time.", bundle: #bundle)
        case .waitingForFolder(let holder?, false): String(
            localized: "Waiting for its build folder: \(holder) is ahead in line for it, and a folder takes one build at a time.",
            bundle: #bundle)
        case .waitingForFolder(nil, _): String(
            localized: "Waiting for its build folder: another run builds in it, and a folder takes one build at a time.", bundle: #bundle)
        case .outputNotCaptured: String(localized: "Output not captured: this run writes to a terminal.", bundle: #bundle)
        case .connectionLost: String(localized: "Connection lost: showing the last state seen. Reconnecting…", bundle: #bundle)
        case .linesSkipped: String(localized: "Earlier output lines are not shown.", bundle: #bundle)
        }
    }

    public var symbol: String {
        switch self {
        case .waiting: "hourglass"
        case .waitingForMemory(let level): SlotWaitReason.memory(level).symbol
        case .waitingForFolder(let holder, let running): SlotWaitReason.folder(holder: holder, running: running).symbol
        case .outputNotCaptured: "terminal"
        case .connectionLost: "wifi.exclamationmark"
        case .linesSkipped: "scissors"
        }
    }

    /// The notice's a11y id suffix (`slot-job-notice-<id>`).
    public var id: String {
        switch self {
        case .waiting: "waiting"
        case .waitingForMemory: "waiting-memory"
        case .waitingForFolder: "waiting-folder"
        case .outputNotCaptured: "not-captured"
        case .connectionLost: "connection-lost"
        case .linesSkipped: "lines-skipped"
        }
    }
}
