import Foundation
import PercolatorClient
import PercolatorProtocol

enum HarnessError: Error, CustomStringConvertible {
    case missingDaemonBinary
    case daemonExited(log: String)
    case daemonDidNotStart(lastError: String, log: String)
    case git(String)
    case alreadyStarted

    var description: String {
        switch self {
        case .missingDaemonBinary: "PERCOLATORD_BINARY is not set or not executable (run through the Percolator scheme)"
        case .daemonExited(let log): "percolatord exited during startup:\n\(log)"
        case .daemonDidNotStart(let lastError, let log): "percolatord did not accept connections in time (last error: \(lastError)):\n\(log)"
        case .git(let message): "git failed: \(message)"
        case .alreadyStarted: "TestDaemon.start() called while the daemon is already running"
        }
    }
}

/// A real `percolatord` in a throwaway `PERCOLATOR_HOME`, with a scripted shell, for UI tests. Short paths on purpose:
/// Unix socket paths are limited to 103 bytes. The daemon is always started with an explicit `PERCOLATOR_HOME`, so a
/// test can never touch `~/.percolator-dev`.
final class TestDaemon {
    struct Seed {
        let project: Project
        let sessions: [Session]
        let repo: URL
    }

    let home: URL
    var socket: URL { home.appending(path: "daemon.sock") }
    private let binary: URL
    private let shell: URL
    private let log: URL
    private var process: Process?
    private var logHandle: FileHandle?

    init() throws {
        guard let path = ProcessInfo.processInfo.environment["PERCOLATORD_BINARY"],
              FileManager.default.isExecutableFile(atPath: path) else { throw HarnessError.missingDaemonBinary }
        binary = URL(fileURLWithPath: path)
        home = URL(fileURLWithPath: "/tmp/pct-\(UUID().uuidString.prefix(6).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        shell = home.appending(path: "fake-shell")
        log = home.appending(path: "daemon.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        try "#!/bin/zsh -f\nstty -echo\nprint -r -- READY\nexec cat\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
    }

    private func logText() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    /// Starts the daemon (again, after `kill`) and waits until it accepts a connection.
    func start() async throws {
        if let process, process.isRunning { throw HarnessError.alreadyStarted }
        try? logHandle?.close()
        let process = Process()
        process.executableURL = binary
        process.environment = [
            "PERCOLATOR_HOME": home.path,
            "PERCOLATOR_TERMINAL_SHELL": shell.path,
            // The throwaway home too: the first terminal's login-shell capture then reads no dotfiles of the real user.
            "HOME": home.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
        ]
        let output = try FileHandle(forWritingTo: log)
        logHandle = output
        try output.seekToEnd()
        process.standardError = output
        process.standardOutput = output
        try process.run()
        self.process = process

        let deadline = Date().addingTimeInterval(20)
        var lastError = "none"
        while Date() < deadline {
            if !process.isRunning { throw HarnessError.daemonExited(log: logText()) }
            do {
                let (client, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
                await client.close()
                return
            } catch {
                lastError = String(describing: error)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HarnessError.daemonDidNotStart(lastError: lastError, log: logText())
    }

    /// SIGKILL: a crash, so nothing is cleaned up (the socket file stays behind).
    func kill() {
        guard let process, process.isRunning else { return }
        Foundation.kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        self.process = nil
    }

    /// Stops the daemon cleanly and removes the throwaway home.
    func stop() {
        if let process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        process = nil
        try? logHandle?.close()
        logHandle = nil
        try? FileManager.default.removeItem(at: home)
    }

    func connect() async throws -> (DaemonClient, Welcome) {
        try await DaemonClient.connect(socketPath: socket, clientKind: .test)
    }

    /// A git repo with one commit, registered as a project, with `sessions` created in it: the first as a root session,
    /// the rest as new worktrees. `committedConfig` is written to a committed `.percolator.json` first.
    func seed(projectName: String = "demo", sessions names: [String] = ["main"], committedConfig: String? = nil) async throws -> Seed {
        let repo = home.appending(path: "repos/\(projectName)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-b", "main"], in: repo)
        try "# \(projectName)\n".write(to: repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        var files = ["README.md"]
        if let committedConfig {
            try committedConfig.write(to: repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8)
            files.append(".percolator.json")
        }
        try git(["add"] + files, in: repo)
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-m", "initial"], in: repo)

        let (client, _) = try await connect()
        do {
            guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
                throw ClientError.unexpectedResponse
            }
            var sessions: [Session] = []
            for (index, name) in names.enumerated() {
                let workspace: WorkspaceRequest = index == 0 ? .root : .newWorktree(branch: nil, baseRef: nil)
                guard case let .session(session) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: name, workspace: workspace))) else {
                    throw ClientError.unexpectedResponse
                }
                sessions.append(session)
            }
            await client.close()
            return Seed(project: project, sessions: sessions, repo: repo)
        } catch {
            await client.close()
            throw error
        }
    }

    private func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw HarnessError.git(String(decoding: output, as: UTF8.self))
        }
    }
}
