import Foundation
import PercolatorClient

/// A terminal view the session can drive: bytes in through `TerminalOutputSink`, keystrokes and size back out.
@MainActor
public protocol TerminalRenderer: TerminalOutputSink {
    var onInput: ((Data) -> Void)? { get set }
    var onResize: ((_ cols: Int, _ rows: Int) -> Void)? { get set }
}

/// Which links a terminal may open: web links only (a program in the terminal must not launch arbitrary URL schemes).
public enum TerminalLinks {
    public static func url(from link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}

/// Passes on a renderer's size changes: not empty ones, not the same size twice.
public struct TerminalSizeFilter: Sendable {
    private var last: (cols: Int, rows: Int)?

    public init() {}

    public mutating func shouldSend(cols: Int, rows: Int) -> Bool {
        guard cols > 0, rows > 0, last?.cols != cols || last?.rows != rows else { return false }
        last = (cols, rows)
        return true
    }
}
