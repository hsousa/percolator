import Foundation
import PercolatorProtocol

/// Reads a background command's output file for `task.output`. The path is the one the daemon recorded from Claude's own
/// output (never the client's); it must still look like `…/tasks/<taskID>.output` and be a regular file that is not a symlink.
enum TaskOutputReader {
    static let maxBytes = 64 * 1024

    /// Absolute, no `.`/`..`/empty components, last two components `tasks/<taskID>.output`, a safe task id.
    static func isOutputPath(_ path: String, taskID: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= TaskBook.maxPathLength, !path.contains("\0"), PercolatorPaths.isSafeFileName(taskID) else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        return parts.last == Substring("\(taskID).output") && parts.dropLast().last == "tasks"
    }

    /// Never throws: a path that fails the shape check, a missing/unreadable/non-regular/symlinked file is an empty answer.
    static func read(path: String?, taskID: String, offset: Int?, running: Bool) -> TaskOutput {
        let empty = TaskOutput(text: "", nextOffset: max(offset ?? 0, 0), running: running, truncated: false)
        guard let path, isOutputPath(path, taskID: taskID) else { return empty }
        // O_NOFOLLOW protects only the last path component from a symlink; the path is daemon-recorded and shape-checked.
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return empty }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return empty }
        let size = Int(info.st_size)
        let tail = offset.map { $0 < 0 || $0 > size } ?? true
        let start = tail ? max(0, size - maxBytes) : offset ?? 0
        var bytes = [UInt8](repeating: 0, count: min(size - start, maxBytes))
        let count = bytes.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, off_t(start)) }
        guard count >= 0 else { return empty }
        bytes.removeLast(bytes.count - count)
        var lower = 0
        if start > 0 { while lower < min(bytes.count, 3), bytes[lower] & 0xC0 == 0x80 { lower += 1 } }
        // A half-written character at the end of a file still growing waits for the next read.
        let reachedEnd = start + count == size
        let upper = reachedEnd && !running ? bytes.count : completeEnd(of: bytes, from: lower)
        let text = String(decoding: bytes[lower ..< max(lower, upper)], as: UTF8.self)
        let next = start + max(lower, upper)
        return TaskOutput(text: text, nextOffset: next, running: running, truncated: tail ? start > 0 : next < size)
    }

    /// The end of `bytes` without a trailing, incomplete multi-byte sequence.
    private static func completeEnd(of bytes: [UInt8], from lower: Int) -> Int {
        var index = bytes.count - 1
        var back = 0
        while index >= lower, back < 3, bytes[index] & 0xC0 == 0x80 {
            index -= 1
            back += 1
        }
        guard index >= lower else { return bytes.count }
        let lead = bytes[index]
        let needed = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
        return bytes.count - index < needed ? index : bytes.count
    }
}
