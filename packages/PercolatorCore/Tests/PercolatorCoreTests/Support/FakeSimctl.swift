import Foundation
@testable import PercolatorCore

/// Scripted `SimctlRunning`. `io <udid> screenshot … <file>` calls behave like Xcode 27's simctl: a successful response is
/// written to the file named by the last argument (stdout stays empty); `screenshotTargets` records each target path and
/// its parent directory's permission bits at the time of the call.
final class FakeSimctl: SimctlRunning, @unchecked Sendable {
    struct ScreenshotTarget: Sendable, Equatable {
        let path: String
        let directoryMode: Int
    }

    private let lock = NSLock()
    private var queue: [Result<Data, Error>]
    private var recorded: [[String]] = []
    private var targets: [ScreenshotTarget] = []

    init(responses: [Data]) { queue = responses.map { .success($0) } }
    init(failures: [Error]) { queue = failures.map { .failure($0) } }
    init(script: [Result<Data, Error>]) { queue = script }

    var calls: [[String]] { lock.withLock { recorded } }
    var screenshotTargets: [ScreenshotTarget] { lock.withLock { targets } }

    func run(_ arguments: [String]) async throws -> Data {
        let output: Data = try lock.withLock {
            recorded.append(arguments)
            guard !queue.isEmpty else { return Data() }
            return try queue.removeFirst().get()
        }
        guard arguments.count >= 3, arguments[0] == "io", arguments[2] == "screenshot", let target = arguments.last,
              target.hasPrefix("/") else { return output }
        let directory = (target as NSString).deletingLastPathComponent
        let mode = ((try? FileManager.default.attributesOfItem(atPath: directory)[.posixPermissions]) as? Int) ?? -1
        lock.withLock { targets.append(ScreenshotTarget(path: target, directoryMode: mode)) }
        try output.write(to: URL(filePath: target))
        return Data()
    }
}
