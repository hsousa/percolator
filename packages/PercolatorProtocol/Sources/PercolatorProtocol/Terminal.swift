import Foundation

public enum TerminalState: String, Codable, Hashable, Sendable {
    case running, exited

    /// Tolerant: a state from a newer peer decodes as `exited`.
    public init(from decoder: any Decoder) throws {
        self = TerminalState(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .exited
    }
}

public struct TerminalInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: TerminalID
    public var name: String
    /// nil: an interactive shell.
    public var command: String?
    public var cwd: String
    public var state: TerminalState
    /// Set when exited normally.
    public var exitCode: Int32?
    /// Set when killed by a signal.
    public var signal: Int32?
    public var createdAt: Date
    /// Name of the configured `terminals` entry this was opened from; nil for a plain shell. A restart or a daemon
    /// restore looks the preset up again by this name, so an edited preset applies and a deleted one isn't run stale.
    public var preset: String?
    /// Set when the daemon brought this terminal back after a restart: a new shell in the same workspace, so the previous
    /// shell's working directory, environment and jobs are gone (the scrollback carries a marker line at that point).
    public var restoredAt: Date?
    /// The foreground program, most specific name first (`["deploy.sh", "bash"]`); nil for a shell at its prompt or an
    /// exited terminal. Live: stored with the session only as a write-behind copy, cleared on exit and at restore (#1392). Decoded lossily and bounded
    /// (`TerminalProgram.bounded`): a malformed value reads as nil, bad entries are dropped.
    public var program: [String]?
    /// Set on a terminal a panel's `terminal.run` started (#1425): a later click of that tab with the same name reruns
    /// here. Added in 208; malformed reads nil.
    public var panelRun: PanelRunLink?

    public init(
        id: TerminalID,
        name: String,
        command: String?,
        cwd: String,
        state: TerminalState = .running,
        exitCode: Int32? = nil,
        signal: Int32? = nil,
        createdAt: Date,
        preset: String? = nil,
        restoredAt: Date? = nil,
        program: [String]? = nil,
        panelRun: PanelRunLink? = nil
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.cwd = cwd
        self.state = state
        self.exitCode = exitCode
        self.signal = signal
        self.createdAt = createdAt
        self.preset = preset
        self.restoredAt = restoredAt
        self.program = program
        self.panelRun = panelRun
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, command, cwd, state, exitCode, signal, createdAt, preset, restoredAt, program, panelRun
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(TerminalID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        command = try container.decodeIfPresent(String.self, forKey: .command)
        cwd = try container.decode(String.self, forKey: .cwd)
        state = try container.decode(TerminalState.self, forKey: .state)
        exitCode = try container.decodeIfPresent(Int32.self, forKey: .exitCode)
        signal = try container.decodeIfPresent(Int32.self, forKey: .signal)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        preset = try container.decodeIfPresent(String.self, forKey: .preset)
        restoredAt = try container.decodeIfPresent(Date.self, forKey: .restoredAt)
        let entries = (try? container.decodeIfPresent([LossyName].self, forKey: .program)) ?? nil
        program = entries.flatMap { TerminalProgram.bounded($0.compactMap(\.value)) }
        panelRun = container.lossy(forKey: .panelRun)
    }

    /// One `program` entry: a non-string reads as nil instead of failing the list.
    private struct LossyName: Decodable {
        let value: String?
        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
    }
}

/// The panel tab a `terminal.run` terminal belongs to (#1425). A click of that tab's `terminal.run` with the same `name`
/// reruns in it once it has exited; another name, tab or panel gets its own terminal.
public struct PanelRunLink: Codable, Hashable, Sendable {
    public var tabID: PanelTabID
    /// The verb's `terminal`, else its command.
    public var name: String
    /// The verb's `close: onSuccess`: the terminal closes when its command exits 0.
    public var closeOnSuccess: Bool?

    public init(tabID: PanelTabID, name: String, closeOnSuccess: Bool? = nil) {
        self.tabID = tabID
        self.name = name
        self.closeOnSuccess = closeOnSuccess
    }
}

/// THE bounds of `TerminalInfo.program` (#1392), applied by the daemon before publishing and by every decoder.
public enum TerminalProgram {
    public static let maxNames = 4
    /// Characters per name.
    public static let maxLength = 64

    /// `names` cleaned (`DeviceName.cleaned`), each cut to `maxLength`, empties and repeats of the previous name dropped,
    /// at most `maxNames`; nil when nothing is left.
    public static func bounded(_ names: [String]) -> [String]? {
        var result: [String] = []
        for raw in names {
            let name = String(DeviceName.cleaned(raw).prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != result.last else { continue }
            result.append(name)
            if result.count == maxNames { break }
        }
        return result.isEmpty ? nil : result
    }
}

public struct TerminalOpenParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    /// Name of a configured `terminals` entry; nil opens a plain interactive shell.
    public var preset: String?
    public var cols: UInt16
    public var rows: UInt16

    public init(sessionID: SessionID, preset: String?, cols: UInt16, rows: UInt16) {
        self.sessionID = sessionID
        self.preset = preset
        self.cols = cols
        self.rows = rows
    }
}

/// Starts a new shell for an exited terminal, keeping its id and scrollback. Answered with the terminal's updated info.
public struct TerminalRestartParams: Codable, Hashable, Sendable {
    public var terminalID: TerminalID
    public var cols: UInt16
    public var rows: UInt16

    public init(terminalID: TerminalID, cols: UInt16, rows: UInt16) {
        self.terminalID = terminalID
        self.cols = cols
        self.rows = rows
    }
}

/// Params for requests that only name a terminal (`terminal.close`, `terminal.unsubscribe`).
public struct TerminalTarget: Codable, Hashable, Sendable {
    public var terminalID: TerminalID
    public init(terminalID: TerminalID) { self.terminalID = terminalID }
}

public struct TerminalResizeParams: Codable, Hashable, Sendable {
    public var terminalID: TerminalID
    public var cols: UInt16
    public var rows: UInt16

    public init(terminalID: TerminalID, cols: UInt16, rows: UInt16) {
        self.terminalID = terminalID
        self.cols = cols
        self.rows = rows
    }
}

/// `terminal.theme` (197, #1385): the appearance a client shows a session's terminals in. The daemon's terminal mirror
/// reports it to programs (OSC 10/11/12, CSI ? 996 n, 997 pushes) while no client is attached; the last report for the
/// session wins, never persisted. `scheme` is required (a value this build doesn't know fails the request); a colour
/// that isn't `#RRGGBB` reads as nil (the daemon keeps its default for it).
public struct TerminalThemeParams: Codable, Hashable, Sendable {
    public enum Scheme: String, Codable, Hashable, Sendable {
        case light, dark
    }

    public var sessionID: SessionID
    public var scheme: Scheme
    /// Default foreground, `#RRGGBB`.
    public var foreground: String?
    /// Default background, `#RRGGBB`.
    public var background: String?

    public init(sessionID: SessionID, scheme: Scheme, foreground: String? = nil, background: String? = nil) {
        self.sessionID = sessionID
        self.scheme = scheme
        self.foreground = foreground
        self.background = background
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        scheme = try container.decode(Scheme.self, forKey: .scheme)
        foreground = ((try? container.decodeIfPresent(String.self, forKey: .foreground)) ?? nil).flatMap(TintHex.normalized)
        background = ((try? container.decodeIfPresent(String.self, forKey: .background)) ?? nil).flatMap(TintHex.normalized)
    }
}

public struct TerminalSubscribeParams: Codable, Hashable, Sendable {
    public var terminalID: TerminalID
    /// Client-chosen, unique per connection.
    public var streamID: UInt32

    public init(terminalID: TerminalID, streamID: UInt32) {
        self.terminalID = terminalID
        self.streamID = streamID
    }
}

public struct TerminalSubscription: Codable, Hashable, Sendable {
    public var terminalID: TerminalID
    public var streamID: UInt32
    /// Data frames cover [replayStart, replayEnd) first, then live bytes from replayEnd, contiguously.
    public var replayStart: UInt64
    public var replayEnd: UInt64
    public var cols: UInt16
    public var rows: UInt16
    public var info: TerminalInfo
    /// true (198+, #1386): [replayStart, replayEnd) is the daemon mirror's VT snapshot (reset, then paint), not the
    /// terminal's own bytes, and the daemon answers every terminal query: the client answers none. nil or false: the
    /// byte replay of an older daemon; the client answers live queries itself.
    public var snapshot: Bool?

    public init(
        terminalID: TerminalID, streamID: UInt32, replayStart: UInt64, replayEnd: UInt64, cols: UInt16, rows: UInt16, info: TerminalInfo,
        snapshot: Bool? = nil
    ) {
        self.terminalID = terminalID
        self.streamID = streamID
        self.replayStart = replayStart
        self.replayEnd = replayEnd
        self.cols = cols
        self.rows = rows
        self.info = info
        self.snapshot = snapshot
    }

    private enum CodingKeys: String, CodingKey {
        case terminalID, streamID, replayStart, replayEnd, cols, rows, info, snapshot
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        terminalID = try container.decode(TerminalID.self, forKey: .terminalID)
        streamID = try container.decode(UInt32.self, forKey: .streamID)
        replayStart = try container.decode(UInt64.self, forKey: .replayStart)
        replayEnd = try container.decode(UInt64.self, forKey: .replayEnd)
        cols = try container.decode(UInt16.self, forKey: .cols)
        rows = try container.decode(UInt16.self, forKey: .rows)
        info = try container.decode(TerminalInfo.self, forKey: .info)
        // Tolerant: a malformed flag reads as an older daemon's byte replay (the client keeps answering).
        snapshot = (try? container.decodeIfPresent(Bool.self, forKey: .snapshot)) ?? nil
    }

    /// Whether the client leaves terminal queries to the daemon and paints the replay as a snapshot.
    public var isSnapshot: Bool { snapshot == true }
}

/// `inputDropped`: input was refused; the daemon then discards all further input to that terminal (on every stream
/// the client has used for it) until the client resubscribes (or unsubscribes), so clients should resubscribe to recover.
public enum TerminalNoticeKind: String, Codable, Hashable, Sendable {
    case exited, closed, overflow, inputDropped

    /// Tolerant: a kind from a newer peer decodes as `closed`.
    public init(from decoder: any Decoder) throws {
        self = TerminalNoticeKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .closed
    }
}

public struct TerminalNotice: Codable, Hashable, Sendable {
    public var terminalID: TerminalID
    public var streamID: UInt32
    public var kind: TerminalNoticeKind

    public init(terminalID: TerminalID, streamID: UInt32, kind: TerminalNoticeKind) {
        self.terminalID = terminalID
        self.streamID = streamID
        self.kind = kind
    }
}

/// Binary payload of a `FrameKind.data` frame. Daemon to client: terminal output at `offset`.
/// Client to daemon: input for the stream; `offset` is ignored (send 0).
/// Layout: u32 big-endian stream ID, u64 big-endian offset, then the bytes.
public struct TerminalData: Sendable, Equatable {
    public static let headerLength = 12
    public static let maxChunk = 256 * 1024
    /// Stream ids with the top bit set are reserved (v79: formerly the port tunnel's): terminal ids never have it, the
    /// daemon refuses `terminal.subscribe` for one, and both peers drop data frames carrying it.
    public static let reservedStreamFlag: UInt32 = 0x8000_0000
    public static func isReservedStream(_ streamID: UInt32) -> Bool { streamID & reservedStreamFlag != 0 }

    public var streamID: UInt32
    public var offset: UInt64
    public var bytes: Data

    public init(streamID: UInt32, offset: UInt64, bytes: Data) {
        self.streamID = streamID
        self.offset = offset
        self.bytes = bytes
    }

    public func frame() -> Frame {
        var payload = Data(capacity: Self.headerLength + bytes.count)
        withUnsafeBytes(of: streamID.bigEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: offset.bigEndian) { payload.append(contentsOf: $0) }
        payload.append(bytes)
        return Frame(kind: .data, payload: payload)
    }

    /// nil unless `frame` is a data frame with at least a full header.
    public init?(frame: Frame) {
        guard frame.kind == .data, frame.payload.count >= Self.headerLength else { return nil }
        let payload = frame.payload
        let start = payload.startIndex
        var streamID: UInt32 = 0
        for index in start..<(start + 4) { streamID = streamID << 8 | UInt32(payload[index]) }
        var offset: UInt64 = 0
        for index in (start + 4)..<(start + Self.headerLength) { offset = offset << 8 | UInt64(payload[index]) }
        self.init(streamID: streamID, offset: offset, bytes: Data(payload[(start + Self.headerLength)...]))
    }
}

/// What the daemon writes into a terminal's stream before a new program starts on top of an old one's output (a restore
/// after a daemon restart, a restart). A program that died without cleaning up (killed, or still running when the daemon
/// stopped) leaves its modes in the scrollback: replayed, they would hold the new shell in the alternate screen, keep
/// mouse tracking on (every mouse move then reaches the prompt as `35;col;rowM`) and keep the kitty keyboard protocol
/// encoding keys the shell can't read. This turns them back off for any renderer replaying the stream. The alternate
/// screen is left with 1047, not 1049: 1049 also restores a saved cursor, which here would be stale.
public enum TerminalModeReset {
    public static let sequence = [
        "\u{1B}[?1047l", // normal screen
        "\u{1B}[?9l", "\u{1B}[?1000l", "\u{1B}[?1001l", "\u{1B}[?1002l", "\u{1B}[?1003l", // mouse tracking
        "\u{1B}[?1005l", "\u{1B}[?1006l", "\u{1B}[?1015l", "\u{1B}[?1016l", // mouse encodings
        "\u{1B}[?1004l", // focus reports
        "\u{1B}[?2004l", // bracketed paste
        "\u{1B}[?2026l", // synchronized output
        "\u{1B}[?2031l", "\u{1B}[?2048l", // colour scheme and in-band size reports (the daemon's mirror answers them, #1385)
        "\u{1B}[<99u", "\u{1B}[=0;1u", // kitty keyboard: pop the whole stack, no flags
        "\u{1B}[>4m", // modifyOtherKeys
        "\u{1B}[!p", // DECSTR: cursor shown, cursor keys and keypad normal, attributes and margins reset
    ].joined()
}
