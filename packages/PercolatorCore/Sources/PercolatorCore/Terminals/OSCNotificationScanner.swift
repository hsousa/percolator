import Foundation
import PercolatorProtocol
import Synchronization

/// A notification a program asked for by printing OSC 9 / OSC 777 (#194), already sanitized: `title` nil when empty,
/// `body` possibly empty (never both).
struct TerminalAlert: Hashable, Sendable {
    let title: String?
    let body: String
}

/// Finds OSC 9 (`ESC ] 9 ; text`) and OSC 777 (`ESC ] 777 ; notify ; title ; body`) in a terminal's output, terminated
/// by BEL or `ESC \` (never 0x9C). Stateful across arbitrary chunk boundaries; every other escape sequence (CSI, other
/// OSCs, …) is ignored. A payload over `maxPayloadBytes` is discarded whole, up to its terminator. One per launch: a
/// restarted or restored shell starts from a fresh scanner. Fed on the pty reader thread; the lock is uncontended.
final class OSCNotificationScanner: Sendable {
    static let maxPayloadBytes = 4096

    private enum Mode {
        case ground
        /// Saw ESC outside an OSC.
        case escape
        /// Inside an OSC payload.
        case osc
        /// Saw ESC inside an OSC payload (`ESC \` ends it; anything else abandons it).
        case oscEscape
    }

    private struct State {
        var mode = Mode.ground
        var payload: [UInt8] = []
        var overflowed = false
    }

    private let state = Mutex(State())

    func feed(_ data: Data) -> [TerminalAlert] {
        state.withLock { state in
            // Most output has no escape at all.
            if state.mode == .ground, !data.contains(0x1B) { return [] }
            var alerts: [TerminalAlert] = []
            for byte in data { Self.step(byte, &state, into: &alerts) }
            return alerts
        }
    }

    func reset() {
        state.withLock { $0 = State() }
    }

    private static func step(_ byte: UInt8, _ state: inout State, into alerts: inout [TerminalAlert]) {
        switch state.mode {
        case .ground:
            if byte == 0x1B { state.mode = .escape }
        case .escape:
            if byte == 0x5D { // ]
                state.mode = .osc
                state.payload.removeAll(keepingCapacity: true)
                state.overflowed = false
            } else if byte != 0x1B {
                state.mode = .ground
            }
        case .osc:
            switch byte {
            case 0x07: finish(&state, into: &alerts)
            case 0x1B: state.mode = .oscEscape
            default:
                guard !state.overflowed else { return }
                if state.payload.count >= maxPayloadBytes {
                    state.overflowed = true
                    state.payload = []
                } else {
                    state.payload.append(byte)
                }
            }
        case .oscEscape:
            if byte == 0x5C { // \
                finish(&state, into: &alerts)
            } else {
                // An unterminated OSC interrupted by another escape: drop it and read this byte as following an ESC.
                state.payload = []
                state.overflowed = false
                state.mode = .escape
                step(byte, &state, into: &alerts)
            }
        }
    }

    private static func finish(_ state: inout State, into alerts: inout [TerminalAlert]) {
        defer {
            state.mode = .ground
            state.payload.removeAll(keepingCapacity: state.payload.count <= 256)
            state.overflowed = false
        }
        guard !state.overflowed, let alert = parse(state.payload) else { return }
        alerts.append(alert)
    }

    /// `9;text` (not a `9;<digits>;…` ConEmu subcommand) or `777;notify;title[;body]`; nil for anything else. Matched on
    /// bytes: Character-level matching would let a combining mark after `;` merge into one grapheme with it.
    static func parse(_ payload: [UInt8]) -> TerminalAlert? {
        let semicolon = UInt8(ascii: ";")
        if payload.starts(with: Array("9;".utf8)) {
            let message = payload.dropFirst(2)
            if isSubcommand(message) { return nil }
            return TerminalNotificationSanitizer.alert(title: nil, body: String(decoding: message, as: UTF8.self))
        }
        if payload.starts(with: Array("777;".utf8)) {
            let fields = payload.dropFirst(4).split(separator: semicolon, maxSplits: 2, omittingEmptySubsequences: false)
            guard let verb = fields.first, Array(verb) == Array("notify".utf8), fields.count >= 2 else { return nil }
            return TerminalNotificationSanitizer.alert(
                title: String(decoding: fields[1], as: UTF8.self),
                body: fields.count > 2 ? String(decoding: fields[2], as: UTF8.self) : ""
            )
        }
        return nil
    }

    /// `^\d+;`: ConEmu's `9;4;…` progress and friends.
    private static func isSubcommand(_ message: ArraySlice<UInt8>) -> Bool {
        let digits = message.prefix { $0 >= 0x30 && $0 <= 0x39 }
        return !digits.isEmpty && message.dropFirst(digits.count).first == UInt8(ascii: ";")
    }
}

/// Terminal-supplied text made safe to show (#194): C0/C1 controls, DEL, bidi controls and every format (Cf) scalar incl. zero-width, soft hyphen, tags
/// go, as do Default_Ignorable_Code_Point scalars (Hangul fillers U+115F/1160/3164/FFA0, CGJ, …; variation selectors
/// FE00-FE0F stay so emoji render) and the blank braille U+2800: nothing invisible can pose as an empty title; tabs and line breaks become spaces; whitespace runs collapse to one space and the ends are trimmed; title capped
/// at 80 and body at 240 characters AND scalars (a flood of combining marks is one Character).
enum TerminalNotificationSanitizer {
    static let maxTitle = 80
    static let maxBody = 240

    /// The alert for this raw text, or nil when nothing is left of either.
    static func alert(title: String?, body: String) -> TerminalAlert? {
        let title = title.map { sanitize($0, limit: maxTitle) } ?? ""
        let body = sanitize(body, limit: maxBody)
        guard !title.isEmpty || !body.isEmpty else { return nil }
        return TerminalAlert(title: title.isEmpty ? nil : title, body: body)
    }

    static func sanitize(_ text: String, limit: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\t" || scalar == "\n" || scalar == "\r" {
                scalars.append(" ")
            } else if !isStripped(scalar) {
                scalars.append(scalar)
            }
        }
        let words = String(scalars).split(whereSeparator: \.isWhitespace)
        let collapsed = words.joined(separator: " ")
        // Whichever cap hits first: Characters (visible length) or scalars (a combining-mark flood is one Character).
        var capped = collapsed.count > limit ? String(collapsed.prefix(limit)) : collapsed
        if capped.unicodeScalars.count > limit {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: capped.unicodeScalars.prefix(limit))
            capped = String(view)
        }
        return capped == collapsed ? collapsed : capped.trimmingCharacters(in: .whitespaces)
    }

    private static func isStripped(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00 ... 0x1F, 0x7F ... 0x9F: true
        case 0x202A ... 0x202E, 0x2066 ... 0x2069, 0x200E, 0x200F, 0x061C: true
        case 0x200B ... 0x200D, 0x2060, 0xFEFF, 0x00AD, 0x180E, 0xE0000 ... 0xE007F: true
        case 0x2800, 0x3164, 0xFFA0, 0x115F, 0x1160: true
        case 0xFE00 ... 0xFE0F: false
        default: scalar.properties.generalCategory == .format || scalar.properties.isDefaultIgnorableCodePoint
        }
    }
}

/// At most one terminal notification per `interval` per terminal (#194); excess is dropped, not queued.
final class TerminalAlertRateLimiter: Sendable {
    static let defaultInterval: Duration = .seconds(5)

    private let interval: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let last = Mutex<[TerminalID: ContinuousClock.Instant]>([:])

    init(interval: Duration = TerminalAlertRateLimiter.defaultInterval, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.interval = interval
        self.now = now
    }

    /// True (and the terminal's window starts) when `id` hasn't been allowed one within `interval`.
    func allow(_ id: TerminalID) -> Bool {
        let instant = now()
        return last.withLock { last in
            if let previous = last[id], instant - previous < interval { return false }
            last[id] = instant
            return true
        }
    }

    func forget(_ id: TerminalID) {
        _ = last.withLock { $0.removeValue(forKey: id) }
    }
}

/// Where a terminal's alerts go (#194): rate-limited, then to the handler the daemon set. Called on reader threads, so
/// it never blocks: the handler must hand off (the daemon's starts a task on `HostNotifier`).
final class TerminalAlertRouter: Sendable {
    typealias Handler = @Sendable (_ session: SessionID, _ terminal: TerminalID, _ title: String?, _ body: String) -> Void

    let limiter: TerminalAlertRateLimiter
    private let handler = Mutex<Handler?>(nil)

    init(limiter: TerminalAlertRateLimiter = TerminalAlertRateLimiter()) {
        self.limiter = limiter
    }

    func setHandler(_ handler: Handler?) {
        self.handler.withLock { $0 = handler }
    }

    func route(_ alerts: [TerminalAlert], session: SessionID, terminal: TerminalID) {
        guard !alerts.isEmpty, let handler = handler.withLock({ $0 }) else { return }
        for alert in alerts where limiter.allow(terminal) {
            handler(session, terminal, alert.title, alert.body)
        }
    }
}
