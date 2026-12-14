import Dispatch
import Foundation
import os
import PercolatorProtocol
import PercolatorVT
import Synchronization

/// An 8-bit sRGB colour a mirror reports to programs.
struct TerminalMirrorColor: Hashable, Sendable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8

    /// `#RRGGBB` (already normalised on the wire); nil otherwise.
    init?(hex: String?) {
        guard let hex, let components = TintHex.normalized(hex), let value = UInt32(components.dropFirst(), radix: 16) else { return nil }
        self.init(red: UInt8((value >> 16) & 0xFF), green: UInt8((value >> 8) & 0xFF), blue: UInt8(value & 0xFF))
    }

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    fileprivate var vt: VTColor { VTColor(red: red, green: green, blue: blue) }
}

/// The appearance a mirror reports (OSC 10/11/12, CSI ? 996 n, 997 pushes): the last `terminal.theme` a client sent for
/// the session, else `default`.
struct TerminalMirrorTheme: Hashable, Sendable {
    enum Scheme: Sendable { case light, dark }

    var scheme: Scheme
    var foreground: TerminalMirrorColor
    var background: TerminalMirrorColor

    /// macOS's dark text colours (`textColor`, `textBackgroundColor` in Dark Aqua): what a Mac client shows by default.
    static let `default` = TerminalMirrorTheme(
        scheme: .dark, foreground: TerminalMirrorColor(red: 0xFF, green: 0xFF, blue: 0xFF),
        background: TerminalMirrorColor(red: 0x1E, green: 0x1E, blue: 0x1E)
    )

    init(scheme: Scheme, foreground: TerminalMirrorColor, background: TerminalMirrorColor) {
        self.scheme = scheme
        self.foreground = foreground
        self.background = background
    }

    /// A colour the client left out keeps the default's.
    init(_ params: TerminalThemeParams) {
        self.init(
            scheme: params.scheme == .light ? .light : .dark,
            foreground: TerminalMirrorColor(hex: params.foreground) ?? Self.default.foreground,
            background: TerminalMirrorColor(hex: params.background) ?? Self.default.background
        )
    }
}

/// One terminal's headless libghostty-vt mirror (ADR 0049): fed every byte the terminal shows, in order, on its own
/// serial queue (the library isn't reentrant; nothing touches `terminal` off that queue). It answers the queries in
/// output fed with `answering` (no client got those bytes live) by writing to its reply target, the PTY.
final class TerminalMirror: @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "terminals")
    /// Answers produced while no target is set (a process's first bytes race its launch), at most this many bytes.
    static let maxHeldReplies = 4096
    /// Scrollback kept, in lines (#1385).
    static let scrollbackLines = 10_000
    /// Bytes fed but not yet parsed past which a blocking feed waits for the parser (backpressure on the PTY reader).
    static let defaultMaxPendingBytes = 8 << 20

    private struct Target {
        var send: (@Sendable (Data) -> Void)?
        var held = Data()
    }

    private let queue = DispatchQueue(label: "dev.percolator.terminal-mirror", qos: .utility)
    private let terminal: VTTerminal
    private let target = Mutex(Target())
    /// The compression activity token the last finished compression saw; queue only.
    private var compressedAt: UInt64?
    /// Queue only: where the output switches to the alternate screen, and the primary screen formatted at that switch
    /// (nil while the primary is active).
    private var altEntries = AltScreenEntryScanner()
    private var primary: [UInt8]?
    private let pending = Atomic<Int>(0)
    private let maxPendingBytes: Int
    private let maxSnapshotBytes: Int

    init(
        columns: UInt16, rows: UInt16, theme: TerminalMirrorTheme, maxPendingBytes: Int = TerminalMirror.defaultMaxPendingBytes,
        maxSnapshotBytes: Int = TerminalMirror.defaultMaxSnapshotBytes
    ) throws {
        self.maxPendingBytes = maxPendingBytes
        self.maxSnapshotBytes = maxSnapshotBytes
        terminal = try VTTerminal(
            columns: max(columns, 1), rows: max(rows, 1), scrollbackLines: Self.scrollbackLines,
            version: "Percolator \(PercolatorCoreVersion.current)"
        )
        Self.apply(theme, to: terminal)
    }

    /// Where answers go (the PTY's input). Nil (the process exited) drops what was held and holds again, for the next
    /// process (a restart); a target gets the answers held since.
    func setReplyTarget(_ send: (@Sendable (Data) -> Void)?) {
        let held: Data = target.withLock { target in
            target.send = send
            defer { target.held = Data() }
            return send == nil ? Data() : target.held
        }
        if let send, !held.isEmpty { send(held) }
    }

    private func reply(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        let data = Data(bytes)
        let send: (@Sendable (Data) -> Void)? = target.withLock { target in
            if let send = target.send { return send }
            if target.held.count + data.count <= Self.maxHeldReplies { target.held.append(data) }
            return nil
        }
        send?(data)
    }

    /// Feeds `bytes`; with `answering`, the queries among them are answered. With `blocking` (the PTY reader thread, never
    /// an actor) a feed that would take the backlog past `maxPendingBytes` waits until the parser has caught up with it.
    func feed(_ bytes: Data, answering: Bool, blocking: Bool = false) {
        let backlog = enqueue(bytes, answering: answering)
        if blocking { waitForParser(backlog: backlog) }
    }

    /// Queues `bytes` for the parser without ever blocking (safe under the hub's lock: the hub orders feeds and snapshots
    /// by queueing them under it); returns the backlog after it.
    @discardableResult func enqueue(_ bytes: Data, answering: Bool) -> Int {
        guard !bytes.isEmpty else { return pending.load(ordering: .relaxed) }
        let backlog = pending.add(bytes.count, ordering: .relaxed).newValue
        queue.async { [self] in
            let replies = parse(bytes)
            pending.subtract(bytes.count, ordering: .relaxed)
            if answering { reply(replies) }
        }
        return backlog
    }

    /// Past `maxPendingBytes` of `backlog`, waits until the parser has caught up (the PTY reader only: backpressure).
    func waitForParser(backlog: Int) {
        if backlog > maxPendingBytes { queue.sync {} }
    }

    /// Bytes fed and not yet parsed.
    var pendingBytes: Int { pending.load(ordering: .relaxed) }

    /// Queue only: writes `bytes`, formatting the primary screen just before each switch to the alternate screen (the
    /// formatter reads only the active screen); the cached primary goes once the primary is active again.
    private func parse(_ bytes: Data) -> [UInt8] {
        var replies: [UInt8] = []
        var start = bytes.startIndex
        for offset in altEntries.entries(in: bytes) {
            let final = bytes.index(bytes.startIndex, offsetBy: offset)
            replies += terminal.write(bytes[start..<final])
            if !terminal.isAlternateScreen {
                do throws(VTError) {
                    primary = try boundedSnapshot()
                } catch {
                    primary = nil
                    Self.logger.error("Couldn't format a terminal mirror's primary screen: code \(error.code)")
                }
            }
            start = final
        }
        replies += terminal.write(bytes[start...])
        if !terminal.isAlternateScreen { primary = nil }
        return replies
    }

    /// Rows of scrollback an attach snapshot carries (#1386): the mirror keeps `scrollbackLines`.
    static let snapshotHistoryRows = 5_000
    /// Bytes past which a snapshot drops its oldest history rows: half a client's unread-output limit (8 MiB), so a
    /// history of heavily styled rows can't make every attach overflow.
    static let defaultMaxSnapshotBytes = 4 << 20

    /// Queue only: the active screen with up to `snapshotHistoryRows` of history, fewer if it would pass `maxSnapshotBytes`
    /// (the screen alone is always kept).
    private func boundedSnapshot() throws(VTError) -> [UInt8] {
        var rows = Self.snapshotHistoryRows
        var bytes = try terminal.snapshot(historyRows: rows)
        while bytes.count > maxSnapshotBytes, rows > 0 {
            // Most of the bytes are history: scale it to fit, at least halving it each round.
            rows = min(rows / 2, Int(Double(rows) * Double(maxSnapshotBytes) / Double(bytes.count) * 0.9))
            bytes = try terminal.snapshot(historyRows: rows)
        }
        return bytes
    }

    /// Queues a VT snapshot of everything enqueued so far (the hub calls it under its lock, so it matches the subscriber's
    /// start). In the alternate screen: the primary as it was at the switch, the mode reset, then the alternate screen.
    func enqueueSnapshot() -> TerminalSnapshotTicket {
        let ticket = TerminalSnapshotTicket()
        queue.async { [self] in
            do throws(VTError) {
                guard terminal.isAlternateScreen else {
                    ticket.fulfil(try boundedSnapshot())
                    return
                }
                ticket.fulfil((primary ?? []) + Array(TerminalModeReset.sequence.utf8) + (try terminal.snapshot(historyRows: 0)))
            } catch {
                Self.logger.error("Couldn't snapshot a terminal mirror: code \(error.code)")
                ticket.fulfil([])
            }
        }
        return ticket
    }

    func resize(columns: UInt16, rows: UInt16, answering: Bool) {
        queue.async { [self] in
            do throws(VTError) {
                let replies = try terminal.resize(columns: columns, rows: rows)
                if answering { reply(replies) }
            } catch {
                Self.logger.error("Couldn't resize a terminal mirror to \(columns)x\(rows): code \(error.code)")
            }
        }
    }

    /// Reports `theme` from now on; with `answering`, a program that asked for colour scheme changes (mode 2031) is told.
    func apply(_ theme: TerminalMirrorTheme, answering: Bool) {
        queue.async { [self] in
            let changed = (terminal.colorScheme == .dark) != (theme.scheme == .dark)
            Self.apply(theme, to: terminal)
            if answering, changed { reply(terminal.colorSchemeReport()) }
        }
    }

    private static func apply(_ theme: TerminalMirrorTheme, to terminal: VTTerminal) {
        terminal.colorScheme = theme.scheme == .dark ? .dark : .light
        terminal.setColors(foreground: theme.foreground.vt, background: theme.background.vt, cursor: theme.foreground.vt)
    }

    /// Incremental compression steps per call, so feeds and answers queued behind it wait at most one slice.
    static let compressionSlice = 1_000

    /// Compresses the scrollback when the terminal changed since the last finished compression, a slice of steps per
    /// call (the next tick goes on); false when there was nothing to do. Call it for a terminal that has been quiet (the
    /// supervisor's tick).
    func compressIfChanged() async -> Bool {
        await onQueue { [self] in
            guard compressedAt != terminal.compressionActivity else { return false }
            var result = terminal.compress()
            var steps = 1
            while result == .pending, steps < Self.compressionSlice {
                result = terminal.compress()
                steps += 1
            }
            if result != .pending { compressedAt = terminal.compressionActivity }
            return true
        }
    }

    func residentBytes() async -> UInt64 {
        await onQueue { [self] in terminal.residentBytes + UInt64(primary?.count ?? 0) }
    }

    /// The active screen as plain text, after everything fed so far.
    func screen() async -> String {
        await onQueue { [self] in (try? terminal.formatted(.plain)) ?? "" }
    }

    /// Returns once everything fed so far is parsed.
    func drained() async {
        await onQueue {}
    }

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }
}

/// One pending attach snapshot: fulfilled once on the mirror's queue, awaited by the attach.
final class TerminalSnapshotTicket: Sendable {
    private struct State {
        var bytes: [UInt8]?
        var nextWaiter = 0
        var waiters: [Int: CheckedContinuation<[UInt8]?, Never>] = [:]
    }

    private let state = Mutex(State())

    func fulfil(_ bytes: [UInt8]) {
        let waiters: [CheckedContinuation<[UInt8]?, Never>] = state.withLock { state in
            guard state.bytes == nil else { return [] }
            state.bytes = bytes
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume(returning: bytes) }
    }

    /// The snapshot; nil if the task is cancelled first.
    func value() async -> [UInt8]? {
        let id = state.withLock { state in
            defer { state.nextWaiter += 1 }
            return state.nextWaiter
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[UInt8]?, Never>) in
                // Under the lock, so a cancellation either sees the waiter (and resumes it) or happened before it was added.
                let ready: [UInt8]?? = state.withLock { state in
                    if let bytes = state.bytes { return .some(bytes) }
                    if Task.isCancelled { return .some(nil) }
                    state.waiters[id] = continuation
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(returning: nil)
        }
    }
}
