import Foundation

public struct ReplyChannelError: Error, CustomStringConvertible {
    public let call: String
    public let code: Int32
    public var description: String { "\(call) failed: errno \(code)" }
}

/// Moves the NDJSON reply channel off fd 1 before any private framework is loaded: CoreSimulator/SimulatorKit may
/// print to stdout, which must carry replies only. The old stdout is duplicated to a private close-on-exec fd (the
/// replies), then fd 1 is pointed at stderr (stray prints become diagnostics).
public enum ReplyChannel {
    /// Returns the private descriptor that now reaches the original `standardOutput`.
    public static func redirect(standardOutput: Int32 = STDOUT_FILENO, standardError: Int32 = STDERR_FILENO) throws -> Int32 {
        let replies = fcntl(standardOutput, F_DUPFD_CLOEXEC, 3)
        guard replies >= 0 else { throw ReplyChannelError(call: "dup", code: errno) }
        while dup2(standardError, standardOutput) < 0 {
            guard errno == EINTR else {
                let code = errno
                close(replies)
                throw ReplyChannelError(call: "dup2", code: code)
            }
        }
        return replies
    }

    /// `redirect()` on the process's own fds, as a FileHandle for `WorkerLoop.run(output:)`. Falls back to fd 1 when
    /// the redirect fails (logged): replies still flow, stray framework prints could then corrupt them.
    public static func standardOutputForReplies(
        standardOutput: Int32 = STDOUT_FILENO, standardError: Int32 = STDERR_FILENO,
        log: (String) -> Void = WorkerLoop.logToStandardError
    ) -> FileHandle {
        do {
            return FileHandle(fileDescriptor: try redirect(standardOutput: standardOutput, standardError: standardError), closeOnDealloc: true)
        } catch {
            log("could not move replies off stdout: \(error)")
            return FileHandle(fileDescriptor: standardOutput, closeOnDealloc: false)
        }
    }
}
