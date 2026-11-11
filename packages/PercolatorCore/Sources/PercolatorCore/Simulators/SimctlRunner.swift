import Foundation
import PercolatorProtocol

protocol SimctlRunning: Sendable {
    func run(_ arguments: [String]) async throws -> Data
}

enum SimctlError: Error, Equatable {
    case failed(status: Int32, message: String)
    case timedOut
    case xcrunMissing
    case outputTooLarge
}

/// Runs `xcrun simctl <arguments>` with a deadline and an output cap (exceeding it throws `outputTooLarge`, never a
/// truncated result). Public tooling only; private-API work is the worker's (`Simulators/AGENTS.md`).
/// Runs through `ProcessRunner` (#463): no thread blocked for the run's life (read sources, exit by termination handler,
/// a thread only for the spawn), the deadline and cancellation kill the child's whole process group, and a caller already
/// cancelled never starts the command (a cancelled `erase` must not wipe the device).
struct ProcessSimctlRunner: SimctlRunning {
    var deadline: Duration = .seconds(30)
    var outputLimit: Int = 16 << 20
    var executable = URL(filePath: "/usr/bin/xcrun")
    var prefixArguments = ["simctl"]
    /// Times the deadline (tests drive it).
    var clock: any Clock<Duration> = ContinuousClock()

    static let errorLimit = 4096

    func run(_ arguments: [String]) async throws -> Data {
        let result: ProcessRunner.Captured
        do {
            result = try await ProcessRunner(clock: clock).capture(
                executable, arguments: prefixArguments + arguments, currentDirectory: nil, environment: nil, timeout: deadline,
                input: nil, outputLimit: outputLimit, errorLimit: Self.errorLimit
            )
        } catch is ProcessRunner.LaunchFailed {
            throw SimctlError.xcrunMissing
        } catch is CommandTimedOut {
            throw SimctlError.timedOut
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A pipe read failed: the output can't be trusted.
            throw SimctlError.failed(status: -1, message: "reading simctl output failed: \(error.localizedDescription)")
        }
        if result.stdoutTruncated { throw SimctlError.outputTooLarge }
        guard result.status == 0 else {
            throw SimctlError.failed(status: result.status, message: String(decoding: result.stderr, as: UTF8.self))
        }
        return result.stdout
    }
}
