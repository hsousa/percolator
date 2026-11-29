import Foundation
@testable import PercolatorCore
import SlotsClient
import Synchronization

/// `xcslot shims … --json` without `xcslot`: writes stand-in shim files (line 2 `# fake-shim`) and answers with the
/// real documents. `reply` overrides the answer; `hold` makes calls wait for `release`.
final class FakeShimsControl: ShimsControl {
    static let tools = ["xcodebuild", "swift", "xcrun"]
    static let shim = "#!/bin/sh\n# fake-shim\n"

    private struct State {
        var requests: [ShimsRequest] = []
        var reply: Data??
        var held = false
        var ownFiles = false
        var userInstalled = false
        var gates: [AsyncStream<Void>.Continuation] = []
    }

    private let state = Mutex(State())

    var requests: [ShimsRequest] { state.withLock { $0.requests } }
    /// nil = answer as `xcslot` would; `.some(nil)` = it couldn't be run.
    func reply(_ data: Data??) { state.withLock { $0.reply = data } }
    /// Shims that are the test's own files (`FakeExecutable.installOwn`), for a test that changes one's mode.
    func writeOwnFiles() { state.withLock { $0.ownFiles = true } }
    func hold() { state.withLock { $0.held = true } }
    func release() {
        let gates = state.withLock { state in
            state.held = false
            defer { state.gates = [] }
            return state.gates
        }
        for gate in gates { gate.finish() }
    }

    func run(_ request: ShimsRequest) async -> Data? {
        let wait = state.withLock { state -> AsyncStream<Void>? in
            state.requests.append(request)
            guard state.held else { return nil }
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            state.gates.append(continuation)
            return stream
        }
        if let wait { for await _ in wait {} }
        if let reply = state.withLock({ $0.reply }) { return reply }
        switch request {
        case .install(let directory): return Self.install(directory, own: state.withLock { $0.ownFiles })
        case .uninstall(let directory): return Self.uninstall(directory)
        case .userStatus: return Self.line(SlotsShimsStatus(directory: "/user", installed: state.withLock { $0.userInstalled }))
        case .installUser:
            state.withLock { $0.userInstalled = true }
            return Self.line(SlotsShims(directory: "/user", shims: (Self.tools + ["xcslot"]).map {
                SlotsShims.Shim(tool: $0, path: "/user/\($0)", change: "written")
            }))
        case .uninstallUser:
            state.withLock { $0.userInstalled = false }
            return Self.line(SlotsShimsRemoved(directory: "/user", removed: Self.tools.map { "/user/\($0)" }))
        }
    }

    static func line(_ value: some Encodable) -> Data? {
        (try? SlotsAPI.line(value)).map { Data(($0 + "\n").utf8) }
    }

    private static func isOurs(_ url: URL) -> Bool { (try? String(contentsOf: url, encoding: .utf8)) == shim }

    private static func install(_ directory: URL, own: Bool) -> Data? {
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let paths = tools.map { directory.appending(path: $0) }
        if let foreign = paths.first(where: { files.fileExists(atPath: $0.path) && !isOurs($0) }) {
            return line(SlotsQueueError(code: .foreignFile, message: "\(foreign.path) is not an xcslot shim"))
        }
        let shims = paths.map { path in
            let unchanged = isOurs(path)
            if !unchanged {
                if own { try? FakeExecutable.installOwn(shim, at: path) } else { try? FakeExecutable.install(shim, at: path) }
            }
            return SlotsShims.Shim(tool: path.lastPathComponent, path: path.path, change: unchanged ? "unchanged" : "written")
        }
        return line(SlotsShims(directory: directory.path, shims: shims))
    }

    private static func uninstall(_ directory: URL) -> Data? {
        let files = FileManager.default
        let ours = tools.map { directory.appending(path: $0) }.filter(isOurs)
        for path in ours { try? files.removeItem(at: path) }
        if (try? files.contentsOfDirectory(atPath: directory.path))?.isEmpty == true { try? files.removeItem(at: directory) }
        return line(SlotsShimsRemoved(directory: directory.path, removed: ours.map(\.path)))
    }
}
