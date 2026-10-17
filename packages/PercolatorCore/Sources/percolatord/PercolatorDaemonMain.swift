import Foundation
import PercolatorCore

/// Signal sources must outlive `main`'s locals.
nonisolated(unsafe) private var signalSources: [any DispatchSourceSignal] = []

@main
struct PercolatorDaemonMain {
    private static func fail(_ error: any Error) -> Never {
        let reason = (error as? DaemonError)?.localizedDescription ?? "failed to start: \(error.localizedDescription)"
        FileHandle.standardError.write(Data("percolatord: \(reason)\n".utf8))
        exit(1)
    }

    static func main() async throws {
        // A client vanishing mid-write must surface as an error, not kill the daemon.
        signal(SIGPIPE, SIG_IGN)
        let paths = PercolatorPaths.default()
        let daemon: Daemon
        do {
            daemon = try await Daemon(paths: paths, version: PercolatorCoreVersion.current, ledger: ProcessGroupLedger(url: paths.processGroupsFile))
        } catch {
            fail(error)
        }

        // Installed before `start`, so a signal during a slow restore shuts down cleanly instead of killing the process
        // with restored shells still running.
        let coordinator = ShutdownCoordinator(timeout: 10, killGroups: { daemon.killProcessGroups() }, stop: { await daemon.stop() }, exit: { exit($0) })
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler { @Sendable in
                coordinator.signalReceived()
            }
            source.resume()
            signalSources.append(source)
        }

        do {
            try await daemon.start()
        } catch {
            fail(error)
        }
        FileHandle.standardError.write(Data("percolatord \(PercolatorCoreVersion.current) [\(daemon.hostID)] listening on \(paths.socket.path)\n".utf8))

        while true {
            try await Task.sleep(for: .seconds(3600))
        }
    }
}
