import Foundation
import PercolatorCore

/// Signal sources must outlive `main`'s locals.
nonisolated(unsafe) private var signalSources: [any DispatchSourceSignal] = []

@main
struct PercolatorDaemonMain {
    static func main() async throws {
        // A client vanishing mid-write must surface as an error, not kill the daemon.
        signal(SIGPIPE, SIG_IGN)
        let paths = PercolatorPaths.default()
        let daemon: Daemon
        do {
            daemon = try await Daemon(paths: paths, version: PercolatorCoreVersion.current, ledger: ProcessGroupLedger(url: paths.processGroupsFile))
            try await daemon.start()
        } catch {
            let reason = (error as? DaemonError)?.localizedDescription ?? "failed to start: \(error.localizedDescription)"
            FileHandle.standardError.write(Data("percolatord: \(reason)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("percolatord \(PercolatorCoreVersion.current) [\(daemon.hostID)] listening on \(paths.socket.path)\n".utf8))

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

        while true {
            try await Task.sleep(for: .seconds(3600))
        }
    }
}
