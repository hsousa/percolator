import Foundation
import PercolatorCore

/// Signal sources must outlive `main`'s locals.
nonisolated(unsafe) private var signalSources: [any DispatchSourceSignal] = []

/// Lets only the first termination signal start the shutdown.
private final class ShutdownGate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false

    /// True for the first caller only.
    func begin() -> Bool {
        lock.withLock {
            defer { started = true }
            return !started
        }
    }
}

private let shutdownGate = ShutdownGate()

@main
struct PercolatorDaemonMain {
    static func main() async throws {
        // A client vanishing mid-write must surface as an error, not kill the daemon.
        signal(SIGPIPE, SIG_IGN)
        let paths = PercolatorPaths.default()
        let daemon: Daemon
        do {
            daemon = try await Daemon(paths: paths, version: PercolatorCoreVersion.current)
            try await daemon.start()
        } catch {
            let reason = (error as? DaemonError)?.localizedDescription ?? "failed to start: \(error.localizedDescription)"
            FileHandle.standardError.write(Data("percolatord: \(reason)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("percolatord \(PercolatorCoreVersion.current) [\(daemon.hostID)] listening on \(paths.socket.path)\n".utf8))

        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler { @Sendable in
                // A second signal while stopping force-exits immediately.
                guard shutdownGate.begin() else { exit(1) }
                Task {
                    // Bounded: a stuck stop() must not keep the process alive forever.
                    let stopped = await withTaskGroup(of: Bool.self) { group in
                        group.addTask { await daemon.stop(); return true }
                        group.addTask { try? await Task.sleep(for: .seconds(10)); return false }
                        let first = await group.next() ?? false
                        group.cancelAll()
                        return first
                    }
                    exit(stopped ? 0 : 1)
                }
            }
            source.resume()
            signalSources.append(source)
        }

        while true {
            try await Task.sleep(for: .seconds(3600))
        }
    }
}
