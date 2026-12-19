import Darwin
import Foundation
import Synchronization

/// One command a script asks to run (`percolator.run`/`runAll`): a list of arguments, never a shell line; `arguments[0]`
/// is looked up on `PATH` through `/usr/bin/env` unless it is a path.
public struct ScriptCommand: Sendable, Equatable {
    public var arguments: [String]
    public var stdin: Data?

    public init(arguments: [String], stdin: Data? = nil) {
        self.arguments = arguments
        self.stdin = stdin
    }
}

/// A finished command: its exit status as a shell reports it (127 = not found, 126 = couldn't start, 128 + n = killed by
/// signal n) and both outputs.
public struct ScriptCommandResult: Sendable, Equatable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data

    public init(status: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Runs a script's commands, all of one call at once, and answers in order. Tests inject a fake.
public protocol ScriptCommands: Sendable {
    func run(_ requests: [ScriptCommand]) -> [ScriptCommandResult]
}

/// Real processes, each in parallel, inheriting the runner's working directory and environment (or `environment`).
/// They join the runner's process group, so the daemon's timeout or cancel kill (of the group) ends them too.
public struct ProcessScriptCommands: ScriptCommands {
    /// `/usr/bin/env`'s status when it can't find the program; also a missing path.
    public static let notFoundStatus: Int32 = 127
    /// A program that exists but couldn't be started (permissions, out of processes or descriptors).
    public static let cannotRunStatus: Int32 = 126

    let environment: [String: String]?

    public init(environment: [String: String]? = nil) {
        self.environment = environment
    }

    public func run(_ requests: [ScriptCommand]) -> [ScriptCommandResult] {
        let results = Mutex([ScriptCommandResult](repeating: ScriptCommandResult(status: Self.notFoundStatus), count: requests.count))
        DispatchQueue.concurrentPerform(iterations: requests.count) { index in
            let result = Self.run(requests[index], environment: environment)
            results.withLock { $0[index] = result }
        }
        return results.withLock { $0 }
    }

    static func run(_ request: ScriptCommand, environment: [String: String]?) -> ScriptCommandResult {
        guard let program = request.arguments.first else {
            return ScriptCommandResult(status: notFoundStatus, stderr: Data("No command was given.".utf8))
        }
        let (path, arguments) = program.contains("/") ? (program, request.arguments) : ("/usr/bin/env", ["env"] + request.arguments)
        let out = Pipe()
        let err = Pipe()
        let input = Pipe()
        // Writing to a command that exited without reading fails with EPIPE instead of killing the runner; the signal's
        // disposition is left alone, so commands start with it as usual.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let spawned = spawn(path, arguments: arguments, environment: environment, stdin: input, stdout: out, stderr: err)
        // The parent's copies of the child's ends: closed, so reads end when the child exits.
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        try? input.fileHandleForReading.close()
        guard case .success(let pid) = spawned else {
            try? input.fileHandleForWriting.close()
            let code = if case .failure(let failure) = spawned { failure.code } else { EINVAL }
            return ScriptCommandResult(
                status: code == ENOENT ? notFoundStatus : cannotRunStatus,
                stderr: Data("Couldn't run \(program): \(String(cString: strerror(code)))\n".utf8))
        }
        let errors = Mutex(Data())
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            let data = err.fileHandleForReading.readDataToEndOfFile()
            errors.withLock { $0 = data }
        }
        let data = request.stdin ?? Data()
        DispatchQueue.global().async(group: group) {
            // A command that exits without reading its input closes the pipe: the write fails, nothing else.
            if !data.isEmpty { try? input.fileHandleForWriting.write(contentsOf: data) }
            try? input.fileHandleForWriting.close()
        }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        return ScriptCommandResult(status: wait(for: pid), stdout: output, stderr: errors.withLock { $0 })
    }

    /// `posix_spawn` with the pipes as 0-2, every other descriptor closed, default signal handling and the runner's own
    /// process group (Foundation's `Process` would make it a group leader of its own, out of the daemon's timeout kill).
    private static func spawn(
        _ path: String, arguments: [String], environment: [String: String]?, stdin: Pipe, stdout: Pipe, stderr: Pipe
    ) -> Result<pid_t, SpawnError> {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&actions, stdin.fileHandleForReading.fileDescriptor, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout.fileHandleForWriting.fileDescriptor, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr.fileHandleForWriting.fileDescriptor, 2)
        var defaults = sigset_t()
        sigfillset(&defaults)
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &unblocked)
        posix_spawnattr_setpgroup(&attributes, getpgrp())
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        let environment = (environment ?? ProcessInfo.processInfo.environment).map { "\($0.key)=\($0.value)" }
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        return code == 0 ? .success(pid) : .failure(SpawnError(code: code))
    }

    /// The exit status as a shell reports it: 128 + n for a child killed by signal n.
    private static func wait(for pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    struct SpawnError: Error {
        var code: Int32
    }
}
