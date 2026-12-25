import Darwin
import Foundation
import Slots
import SlotsClient

/// `xcslot shim <tool> -- args…` (what the PATH shims exec): runs the real tool, queued or directly per `ShimPlan`.
struct ShimCommand {
    let tool: ShimTool
    let arguments: [String]
    let environment: [String: String]
    let dispositions: SignalDispositions

    func execute() async -> Int32 {
        var environment = environment
        // ADR 0031: the checkout's `.xcode-version` when `DEVELOPER_DIR` is unset; in the env of the exec'd tool too.
        if tool != .xcrun {
            let choice = XcodeCommand.shimChoice(directory: Paths.currentDirectory, environment: environment)
            if let note = choice.note { Console.error(note) }
            if let developerDir = choice.developerDir {
                environment[XcodeShimChoice.variable] = developerDir
                setenv(XcodeShimChoice.variable, developerDir, 1)
            }
        }
        guard let real = ShimResolver.resolve(
            tool: tool, path: environment["PATH"], isExecutableFile: Self.isExecutableFile, isShim: Self.isShim
        ) else {
            Console.error("xcslot: \(tool.rawValue) not found on PATH (outside xcslot shims)")
            return ExitCode.notFound
        }
        var command = [real] + arguments
        if tool == .xcrun { command = SimctlIsolation.command(command, environment: environment) }
        switch ShimPlan.decide(tool: tool, arguments: arguments) {
        case .passthrough:
            return ChildProcess.exec(command, mask: dispositions.inheritedMask)
        case .queue:
            // Fail-safe: a shim never stops the real tool, so a lock-order refusal runs it unqueued (still device-leased).
            if VMRoute.isCandidate(command, environment: environment),
               let status = VMRouteCommand(command: command, environment: environment, dispositions: dispositions).execute() {
                return status
            }
            if let status = await TestSplitCommand(command: command, environment: environment, dispositions: dispositions).execute() {
                return status
            }
            if let status = TestRerunCommand(environment: environment, dispositions: dispositions).execute(
                command, pool: PoolConfig.xcodePool, weight: "auto:1", label: TestRerunCommand.label(command)
            ) { return status }
            let directory = Paths.currentDirectory
            let options = CLIParse.shimRunOptions(
                command: command, environment: environment, directory: directory.path,
                root: WorkspaceIdentity.detect(from: directory).worktree
            )
            return await RunCommand(options: options, environment: environment, dispositions: dispositions, unqueuedOnRefusal: tool).execute()
        }
    }

    /// Regular file with the execute bit for us (directories never count).
    static func isExecutableFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && access(path, X_OK) == 0
    }

    /// Our shim marker within the first 256 bytes.
    static func isShim(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256) else { return false }
        return ShimScript.isShim(prefix: data)
    }
}
