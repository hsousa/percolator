import Darwin
import Foundation
import Slots

/// `xcslot shim <tool> -- args…` (what the PATH shims exec): runs the real tool, queued or directly per `ShimPlan`.
struct ShimCommand {
    let tool: ShimTool
    let arguments: [String]
    let environment: [String: String]
    let dispositions: SignalDispositions

    func execute() async -> Int32 {
        guard let real = ShimResolver.resolve(
            tool: tool, path: environment["PATH"], isExecutableFile: Self.isExecutableFile, isShim: Self.isShim
        ) else {
            Console.error("xcslot: \(tool.rawValue) not found on PATH (outside xcslot shims)")
            return ExitCode.notFound
        }
        let command = [real] + arguments
        switch ShimPlan.decide(tool: tool, arguments: arguments) {
        case .passthrough:
            return ChildProcess.exec(command, mask: dispositions.inheritedMask)
        case .queue:
            // Fail-safe: a shim never stops the real tool, so a lock-order refusal runs it unqueued.
            if case .refuse(let reason) = Nesting.decide(pool: PoolConfig.xcodePool, environment: environment) {
                Console.error("\(reason); running \(tool.rawValue) unqueued")
                return ChildProcess.exec(command, mask: dispositions.inheritedMask)
            }
            let options = CLIParse.shimRunOptions(command: command, environment: environment)
            return await RunCommand(options: options, environment: environment, dispositions: dispositions).execute()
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
