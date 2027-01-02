import Foundation
import OSLog
import PercolatorCore
import PercolatorProtocol

/// Signal sources must outlive `main`'s locals.
nonisolated(unsafe) private var signalSources: [any DispatchSourceSignal] = []

@main
struct PercolatorDaemonMain {
    private static func fail(_ error: any Error) -> Never {
        FileHandle.standardError.write(Data("percolatord: \(DaemonError.startupMessage(for: error))\n".utf8))
        exit(1)
    }

    static func main() async throws {
        let arguments = DaemonArguments(CommandLine.arguments)
        // Before anything is opened: another copy's daemon must not touch the state the installed one owns (#1611).
        InstalledDaemon.switchIfNeeded(launchAgent: arguments.menuBarHelper != nil)
        // A client vanishing mid-write must surface as an error, not kill the daemon.
        signal(SIGPIPE, SIG_IGN)
        let paths = PercolatorPaths.default()
        let daemon: Daemon
        do {
            daemon = try await Daemon(
                paths: paths, version: PercolatorCoreVersion.current, ledger: ProcessGroupLedger(url: paths.processGroupsFile),
                terminalShell: TerminalShellOverride.url(), catalogProbe: CatalogProbeSwitch.isEnabled(),
                autoName: AutoNameSwitch.isEnabled(),
                protocolVersion: ProtocolVersionOverride.protocolVersion(), testProviders: TestProviderSwitch.ids(),
                systemAccountStatus: SystemStatusSwitch.isEnabled(), gitStatus: GitStatusSwitch.isEnabled(),
                remoteAnyPort: RemoteAnyPortSwitch.isEnabled(), fullDiskAccess: .system(), simulators: SimulatorOverride.current(),
                lowSpaceMonitor: true, trackBootedSimulators: BootedSimulatorsSwitch.isEnabled(), keepAwake: true,
                conversationMoveHome: ConversationMoveSwitch.userHome(), cloneGitConfig: CloneTestConfig.url()
            )
        } catch {
            fail(error)
        }

        // Installed before `start`, so a signal during a slow restore shuts down cleanly instead of killing the process
        // with restored shells still running.
        for problem in arguments.problems { FileHandle.standardError.write(Data("percolatord: \(problem)\n".utf8)) }
        // Only the LaunchAgent passes --menu-bar (#110): `swift run`, TestDaemon and the VM harness never spawn a helper.
        let menuBar = arguments.menuBarHelper.map { MenuBarSupervisor(executable: $0) }
        // `daemon.forceStop()` kills every group in the shared registry, the menu bar helper's included.
        let selfRestart = LaunchdSelfRestart.current(launchAgent: arguments.menuBarHelper != nil)
        let coordinator = ShutdownCoordinator(
            timeout: ShutdownCoordinator.defaultTimeout, killGroups: { daemon.forceStop() },
            stop: {
                await menuBar?.stop()
                await daemon.stop()
            },
            exit: { code in selfRestart.exit(code: code, terminate: { exit($0) }) }
        )
        // `daemon.shutdown` (#110): the same bounded stop, exiting 0 for a quit or 75 for a restart.
        daemon.onShutdownRequest({ coordinator.requested(restart: $0) }, release: { coordinator.releaseRequested() })
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler { @Sendable in
                coordinator.signalReceived()
            }
            source.resume()
            signalSources.append(source)
        }

        let started: Bool
        do {
            try await daemon.start()
            started = true
        } catch {
            // A signal or request mid-start: the coordinator's stop is under way and exits with its own code.
            if coordinator.isFatalStartFailure(error) { fail(error) }
            started = false
        }
        if started {
            // Before the helper starts, so its first connect can get a ticket. Without it no one is verified as the person.
            if let service = arguments.personService {
                do {
                    try await daemon.startPersonRendezvous(
                        service: service, daemonDirectory: ExecutableLocation.directory(), menuBarExecutable: arguments.menuBarHelper
                    )
                } catch {
                    FileHandle.standardError.write(Data("percolatord: no person rendezvous on \(service): \(error)\n".utf8))
                    // Also kept in the system log (#561): a LaunchAgent's stderr goes nowhere, and without the rendezvous
                    // every client of the enforcing gate is unverified.
                    Logger(subsystem: "dev.percolator.daemon", category: "person")
                        .error("no person rendezvous on \(service, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            } else {
                // Release always (#541); DEBUG only for UI tests (`TestDaemon(personGate:)`).
                await daemon.enforcePersonGateWithoutRendezvous()
            }
            // After the socket listens, so the helper's first connect finds it.
            await menuBar?.start()
            FileHandle.standardError.write(Data("percolatord \(PercolatorCoreVersion.current) [\(daemon.hostID)] listening on \(paths.socket.path)\n".utf8))
            let remote = await daemon.remoteStatus
            if remote.enabled {
                let listening = remote.listening.isEmpty ? "nothing" : remote.listening.joined(separator: ", ")
                let failure = remote.failure.map { " (\($0))" } ?? ""
                FileHandle.standardError.write(Data("percolatord remote access: listening on \(listening)\(failure)\n".utf8))
            }
        }

        while true {
            try await Task.sleep(for: .seconds(3600))
        }
    }
}
