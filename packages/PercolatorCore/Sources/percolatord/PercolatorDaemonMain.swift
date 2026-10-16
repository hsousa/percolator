import Foundation
import PercolatorCore

/// Signal sources must outlive `main`'s locals.
nonisolated(unsafe) private var signalSources: [any DispatchSourceSignal] = []

@main
struct PercolatorDaemonMain {
    static func main() async throws {
        let paths = PercolatorPaths.default()
        let daemon: Daemon
        do {
            daemon = try await Daemon(paths: paths, version: PercolatorCoreVersion.current)
            try await daemon.start()
        } catch {
            FileHandle.standardError.write(Data("percolatord: failed to start: \(error)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("percolatord \(PercolatorCoreVersion.current) [\(daemon.hostID)] listening on \(paths.socket.path)\n".utf8))

        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler { @Sendable in
                daemon.stop()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }

        while true {
            try await Task.sleep(for: .seconds(3600))
        }
    }
}
