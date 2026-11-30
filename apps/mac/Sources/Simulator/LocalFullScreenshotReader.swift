import Darwin
import Foundation
import PercolatorProtocol

/// Reads the daemon-announced full screenshot file without trusting its path: a regular file (no symlink, FIFO,
/// device, directory) of exactly `expectedSize` bytes (1...`SimulatorFullCapture.maxSize`), never more bytes than that
/// read. Opened non-blocking so a FIFO cannot hang the open.
enum LocalFullScreenshotReader {
    struct Rejected: Error {}

    /// Runs on the global executor, off the main actor.
    @concurrent static func read(_ url: URL, expectedSize: Int) async throws -> Data {
        try readSync(path: url.path, expectedSize: expectedSize)
    }

    static func readSync(path: String, expectedSize: Int) throws -> Data {
        guard (1...SimulatorFullCapture.maxSize).contains(expectedSize) else { throw Rejected() }
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Rejected() }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, Int(info.st_size) == expectedSize else { throw Rejected() }
        // One byte of room past the expected size: a file that grew after fstat is caught, never read whole.
        var data = Data(count: expectedSize + 1)
        var total = 0
        let capacity = data.count
        try data.withUnsafeMutableBytes { buffer in
            while total < capacity {
                let count = Darwin.read(fd, buffer.baseAddress! + total, capacity - total)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Rejected()
                }
                if count == 0 { break }
                total += count
            }
        }
        guard total == expectedSize else { throw Rejected() }
        data.removeLast()
        return data
    }
}
