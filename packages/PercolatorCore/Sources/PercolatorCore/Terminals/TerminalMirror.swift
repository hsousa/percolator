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
    private let pending = Atomic<Int>(0)
    private let maxPendingBytes: Int

    init(columns: UInt16, rows: UInt16, theme: TerminalMirrorTheme, maxPendingBytes: Int = TerminalMirror.defaultMaxPendingBytes) throws {
        self.maxPendingBytes = maxPendingBytes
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
        guard !bytes.isEmpty else { return }
        let backlog = pending.add(bytes.count, ordering: .relaxed).newValue
        let parse: @Sendable () -> Void = { [self] in
            let replies = terminal.write(bytes)
            pending.subtract(bytes.count, ordering: .relaxed)
            if answering { reply(replies) }
        }
        if blocking, backlog > maxPendingBytes { queue.sync(execute: parse) } else { queue.async(execute: parse) }
    }

    /// Bytes fed and not yet parsed.
    var pendingBytes: Int { pending.load(ordering: .relaxed) }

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
        await onQueue { [self] in terminal.residentBytes }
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
