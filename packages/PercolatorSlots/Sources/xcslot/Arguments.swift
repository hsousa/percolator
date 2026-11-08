import Darwin
import Foundation
import Slots

/// Exit codes (spec §1 CLI): the child's own status otherwise.
enum ExitCode {
    static let ok: Int32 = 0
    /// Runtime failure of a non-`run` command (store unreadable, simulator delete failed).
    static let failure: Int32 = 1
    /// `EX_USAGE`: bad arguments, pool lock-order violation.
    static let usage: Int32 = 64
    /// `EX_TEMPFAIL`: gave up waiting for a slot.
    static let gaveUp: Int32 = 75
    /// Killed for exceeding the max run or idle limit.
    static let hung: Int32 = 124
    static let notExecutable: Int32 = 126
    static let notFound: Int32 = 127
}

enum Console {
    static func error(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    static func out(_ text: String) {
        FileHandle.standardOutput.write(Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }
}

/// stderr lines that give up: each write waits for room (`poll`) and writes at most `PIPE_BUF`, and everything stops
/// `wall` seconds after creation (the rest is dropped). SIGPIPE is blocked around the writes (a closed stderr is just
/// dropped output). Used where xcslot must not depend on its consumer: the watchdog's kill and the exit-124 message.
final class BoundedStderr {
    private let deadline: UInt64
    private var gaveUp = false

    init(wall: Double) {
        deadline = DispatchTime.now().uptimeNanoseconds + UInt64(wall * 1e9)
    }

    func write(_ line: String) {
        guard !gaveUp else { return }
        var block = sigset_t(), saved = sigset_t()
        sigemptyset(&block)
        sigaddset(&block, SIGPIPE)
        pthread_sigmask(SIG_BLOCK, &block, &saved)
        defer {
            var pending = sigset_t()
            var caught: Int32 = 0
            if sigpending(&pending) == 0, sigismember(&pending, SIGPIPE) == 1 { sigwait(&block, &caught) }  // our own EPIPE's signal
            pthread_sigmask(SIG_SETMASK, &saved, nil)
        }
        let bytes = Array((line + "\n").utf8)
        var offset = 0
        while offset < bytes.count {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { gaveUp = true; return }
            var fds = [pollfd(fd: 2, events: Int16(POLLOUT), revents: 0)]
            let timeout = Int32(min((deadline - now) / 1_000_000 + 1, 1000))
            if poll(&fds, 1, timeout) < 0 {
                if errno == EINTR { continue }
                gaveUp = true
                return
            }
            if fds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { gaveUp = true; return }
            guard fds[0].revents & Int16(POLLOUT) != 0 else { continue }
            let written = bytes.withUnsafeBytes { Darwin.write(2, $0.baseAddress! + offset, min(512, bytes.count - offset)) }
            if written > 0 {
                offset += written
            } else if written < 0, errno == EINTR || errno == EAGAIN {
                continue
            } else {
                gaveUp = true
                return
            }
        }
    }
}

enum Paths {
    static var currentDirectory: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true) }

    /// `realpath` of `path` (relative to the cwd), else its standardized absolute form.
    static func canonical(_ path: String) -> String {
        let absolute = URL(fileURLWithPath: path, relativeTo: currentDirectory).standardizedFileURL.path
        guard let resolved = realpath(absolute, nil) else { return absolute }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

extension Error {
    /// Short human reason for `queue unavailable (…)` and similar lines.
    var reason: String {
        switch self as? SlotError {
        case .system(let what, let code): "\(what): \(String(cString: strerror(code)))"
        case .invalidPool(let pool): "invalid pool \(pool)"
        case .seqExhausted(let pool): "sequence exhausted in pool \(pool)"
        case .released: "ticket released"
        case .invalidConfig(let reason): "invalid config: \(reason)"
        case nil: "\(self)"
        }
    }
}

/// JSON for `--json` outputs: ISO 8601 dates, sorted keys.
enum JSONOutput {
    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
