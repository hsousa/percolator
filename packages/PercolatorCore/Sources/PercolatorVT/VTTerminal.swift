internal import GhosttyVt

/// The libghostty-vt library this build links (ADR 0049): the version `scripts/ghostty-vt/pin` built it from.
public enum VTLibrary {
    /// `ghostty_build_info(GHOSTTY_BUILD_INFO_VERSION_STRING)`, e.g. "1.1.0".
    public static var version: String {
        var string = GhosttyString()
        guard ghostty_build_info(GHOSTTY_BUILD_INFO_VERSION_STRING, &string) == GHOSTTY_SUCCESS,
              let pointer = string.ptr, string.len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: string.len), as: UTF8.self)
    }
}

/// A failed libghostty-vt call: the C result code.
public struct VTError: Error, Equatable {
    public let code: Int32
}

/// An 8-bit-per-channel sRGB colour.
public struct VTColor: Hashable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    fileprivate var rgb: GhosttyColorRgb { GhosttyColorRgb(r: red, g: green, b: blue) }
}

/// One headless libghostty-vt terminal: feed it a PTY's output, read its state and its answers to queries back. Not
/// thread-safe (the library isn't reentrant): its owner serialises every call.
public final class VTTerminal {
    /// What `formatted(_:)` emits.
    public enum Format {
        /// The text only.
        case plain
        /// VT sequences that recreate the text with its styles.
        case vt
    }

    public enum ColorScheme: Sendable {
        case light
        case dark
    }

    /// What one `compress()` step did.
    public enum Compression: Sendable {
        /// Compressing frees nothing on this platform.
        case unsupported
        /// More work left: call again while the terminal stays idle.
        case pending
        /// Done until the terminal changes.
        case complete
    }

    private let handle: GhosttyTerminal
    /// Answers the parser produced during the current `write`/`resize`.
    private var replies: [UInt8] = []
    /// XTVERSION's answer; lives as long as the terminal (the callback hands the library a pointer into it).
    private let version: UnsafeMutableBufferPointer<UInt8>
    /// What a colour scheme query (CSI ? 996 n) and `colorSchemeReport()` report.
    public var colorScheme: ColorScheme = .dark

    /// `columns` and `rows` must be greater than zero. `scrollbackLines` bounds the history by lines, with no byte cap;
    /// `version` is the XTVERSION answer (empty: the library's own). Mode 2027 (grapheme clustering) starts on and stays
    /// the reset default.
    public init(columns: UInt16, rows: UInt16, scrollbackLines: Int = 10_000, version: String = "") throws(VTError) {
        var handle: GhosttyTerminal?
        let result = ghostty_terminal_new(nil, &handle, columns, rows)
        guard result == GHOSTTY_SUCCESS, let handle else { throw VTError(code: result.rawValue) }
        self.handle = handle
        let bytes = Array(version.utf8)
        self.version = .allocate(capacity: max(bytes.count, 1))
        _ = self.version.initialize(from: bytes)
        try configure(scrollbackLines: scrollbackLines, versionLength: bytes.count)
    }

    deinit {
        ghostty_terminal_free(handle)
        version.deallocate()
    }

    private func configure(scrollbackLines: Int, versionLength: Int) throws(VTError) {
        try set(GHOSTTY_TERMINAL_OPT_USERDATA, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        let writePty: GhosttyTerminalWritePtyFn = { _, userdata, data, length in
            guard let userdata, let data, length > 0 else { return }
            let terminal = Unmanaged<VTTerminal>.fromOpaque(userdata).takeUnretainedValue()
            terminal.replies.append(contentsOf: UnsafeBufferPointer(start: data, count: length))
        }
        try set(GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(writePty, to: UnsafeRawPointer.self))
        let colorScheme: GhosttyTerminalColorSchemeFn = { _, userdata, scheme in
            guard let userdata, let scheme else { return false }
            let terminal = Unmanaged<VTTerminal>.fromOpaque(userdata).takeUnretainedValue()
            scheme.pointee = terminal.colorScheme == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
            return true
        }
        try set(GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, unsafeBitCast(colorScheme, to: UnsafeRawPointer.self))
        if versionLength > 0 {
            let xtversion: GhosttyTerminalXtversionFn = { _, userdata in
                guard let userdata else { return GhosttyString() }
                let terminal = Unmanaged<VTTerminal>.fromOpaque(userdata).takeUnretainedValue()
                return GhosttyString(ptr: UnsafePointer(terminal.version.baseAddress), len: terminal.versionLength)
            }
            try set(GHOSTTY_TERMINAL_OPT_XTVERSION, unsafeBitCast(xtversion, to: UnsafeRawPointer.self))
        }
        self.versionLength = versionLength
        var lines = scrollbackLines
        try set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines)
        var unlimited = Int(bitPattern: UInt.max)
        try set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &unlimited)
        var grapheme = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
        try set(GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &grapheme)
    }

    private var versionLength = 0

    private func set(_ option: GhosttyTerminalOption, _ value: UnsafeRawPointer?) throws(VTError) {
        let result = ghostty_terminal_set(handle, option, value)
        guard result == GHOSTTY_SUCCESS else { throw VTError(code: result.rawValue) }
    }

    private func set<T>(_ option: GhosttyTerminalOption, _ value: inout T) throws(VTError) {
        let result = withUnsafePointer(to: &value) { ghostty_terminal_set(handle, option, $0) }
        guard result == GHOSTTY_SUCCESS else { throw VTError(code: result.rawValue) }
    }

    /// Feeds output bytes to the parser; returns the answers to the queries among them (to be written to the PTY).
    @discardableResult
    public func write(_ bytes: some Sequence<UInt8>) -> [UInt8] {
        let array = Array(bytes)
        array.withUnsafeBufferPointer { buffer in
            ghostty_terminal_vt_write(handle, buffer.baseAddress, buffer.count)
        }
        return takeReplies()
    }

    private func takeReplies() -> [UInt8] {
        defer { replies = [] }
        return replies
    }

    /// Resizes the grid (the primary screen reflows); returns the in-band size report a program asked for (mode 2048).
    @discardableResult
    public func resize(columns: UInt16, rows: UInt16) throws(VTError) -> [UInt8] {
        guard columns > 0, rows > 0 else { throw VTError(code: GHOSTTY_INVALID_VALUE.rawValue) }
        let result = ghostty_terminal_resize(handle, columns, rows, 0, 0)
        guard result == GHOSTTY_SUCCESS else {
            replies = []
            throw VTError(code: result.rawValue)
        }
        return takeReplies()
    }

    /// The default foreground, background and cursor colours: what OSC 10/11/12 queries report.
    public func setColors(foreground: VTColor, background: VTColor, cursor: VTColor) {
        var foreground = foreground.rgb, background = background.rgb, cursor = cursor.rgb
        _ = ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &foreground)
        _ = ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &background)
        _ = ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor)
    }

    /// The unsolicited colour scheme report (CSI ? 997 ; Ps n) for `colorScheme`, or nothing when the program hasn't
    /// asked for them (mode 2031).
    public func colorSchemeReport() -> [UInt8] {
        var mode = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2031, false), value: false)
        guard ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_MODE, &mode) == GHOSTTY_SUCCESS, mode.value else { return [] }
        let scheme = colorScheme == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
        var buffer = [UInt8](repeating: 0, count: 16)
        var written = 0
        let result = buffer.withUnsafeMutableBufferPointer { ghostty_color_scheme_report_encode(scheme, $0.baseAddress, $0.count, &written) }
        guard result == GHOSTTY_SUCCESS else { return [] }
        return Array(buffer.prefix(written))
    }

    /// One bounded step of scrollback compression, for when the terminal is idle.
    public func compress() -> Compression {
        var result = GHOSTTY_TERMINAL_COMPRESSION_RESULT_UNSUPPORTED
        guard ghostty_terminal_compress(handle, GHOSTTY_TERMINAL_COMPRESSION_MODE_INCREMENTAL, &result) == GHOSTTY_SUCCESS else { return .unsupported }
        switch result {
        case GHOSTTY_TERMINAL_COMPRESSION_RESULT_PENDING: return .pending
        case GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE: return .complete
        default: return .unsupported
        }
    }

    /// Changes whenever the terminal changes in a way that makes compression worth running again.
    public var compressionActivity: UInt64 {
        var activity: UInt64 = 0
        _ = ghostty_terminal_compression_activity(handle, &activity)
        return activity
    }

    /// Physical memory the terminal's screens use (both screens, compressed pages at their compressed size).
    public var residentBytes: UInt64 {
        var usage = GhosttyTerminalMemoryUsage()
        usage.size = MemoryLayout<GhosttyTerminalMemoryUsage>.size
        guard ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_MEMORY_USAGE, &usage) == GHOSTTY_SUCCESS else { return 0 }
        return usage.primary_resident_bytes + usage.alternate_resident_bytes
    }

    /// Rows of history above the active screen.
    public var scrollbackRows: Int {
        var rows = 0
        _ = ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &rows)
        return rows
    }

    /// The active screen as text (`format` `.plain`) or as VT sequences (`.vt`), trailing blanks trimmed.
    public func formatted(_ format: Format) throws(VTError) -> String {
        var formatter: GhosttyFormatter?
        var result = ghostty_formatter_terminal_new(nil, &formatter, handle)
        guard result == GHOSTTY_SUCCESS, let formatter else { throw VTError(code: result.rawValue) }
        defer { ghostty_formatter_free(formatter) }
        var emit = format == .plain ? GHOSTTY_FORMATTER_FORMAT_PLAIN : GHOSTTY_FORMATTER_FORMAT_VT
        result = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit)
        guard result == GHOSTTY_SUCCESS else { throw VTError(code: result.rawValue) }
        var buffer: UnsafeMutablePointer<UInt8>?
        var length = 0
        result = ghostty_formatter_format_alloc(formatter, nil, &buffer, &length)
        guard result == GHOSTTY_SUCCESS else { throw VTError(code: result.rawValue) }
        guard let buffer else { return "" }
        defer { ghostty_free(nil, buffer, length) }
        return String(decoding: UnsafeBufferPointer(start: buffer, count: length), as: UTF8.self)
    }
}
