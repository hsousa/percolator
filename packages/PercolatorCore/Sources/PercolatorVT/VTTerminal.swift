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

/// One headless libghostty-vt terminal: feed it a PTY's output, read its state back. Not thread-safe (the library
/// isn't reentrant): its owner serialises every call.
public final class VTTerminal {
    /// What `formatted(_:)` emits.
    public enum Format {
        /// The text only.
        case plain
        /// VT sequences that recreate the text with its styles.
        case vt
    }

    private let handle: GhosttyTerminal

    /// `columns` and `rows` must be greater than zero.
    public init(columns: UInt16, rows: UInt16) throws(VTError) {
        var handle: GhosttyTerminal?
        let result = ghostty_terminal_new(nil, &handle, columns, rows)
        guard result == GHOSTTY_SUCCESS, let handle else { throw VTError(code: result.rawValue) }
        self.handle = handle
    }

    deinit { ghostty_terminal_free(handle) }

    /// Feeds output bytes to the parser.
    public func write(_ bytes: some Sequence<UInt8>) {
        let array = Array(bytes)
        array.withUnsafeBufferPointer { buffer in
            ghostty_terminal_vt_write(handle, buffer.baseAddress, buffer.count)
        }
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
