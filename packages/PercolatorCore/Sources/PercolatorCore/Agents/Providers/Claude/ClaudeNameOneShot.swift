import Foundation
import os

/// The `claude -p` naming one-shot (spec §2 "One-shot"): no tools, no MCP servers, no settings sources, no slash commands and
/// no session persistence (no transcript is written), the daemon home as working directory (so no repo `.claude/` hooks
/// run) and stdin closed at once. Its single JSON answer (`{result, is_error}`) goes through `NameNormalizer`. The process
/// runs through `ManagedProcess` and is always ended (its whole group) before this returns: on its own exit, the timeout or
/// cancellation.
enum ClaudeNameOneShot {
    /// How long the process gets to exit on SIGTERM before its group is killed.
    static let terminateGrace: Duration = .seconds(2)
    /// What is kept of stdout; a real answer is a few hundred bytes.
    static let maxOutputBytes = 64 * 1024
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    static func arguments(model: String, task: String, instructions: String?) -> [String] {
        arguments(model: model, system: NamingPrompt.system, user: NamingPrompt.user(task: task, instructions: instructions))
    }

    /// The flags every one-shot shares, then `system` and `user`.
    private static func arguments(model: String, system: String, user: String) -> [String] {
        [
            "-p", "--model", model, "--output-format", "json", "--tools", "", "--setting-sources", "", "--disable-slash-commands",
            // No transcript on disk: a naming run is not a conversation anyone resumes.
            "--no-session-persistence",
            // No MCP servers: `--tools ""` drops only the built-in tools, and the account's claude.ai connectors (or
            // `~/.claude.json` servers) that connect before the request is sent add their tool schemas to it (#218: ~47k
            // input tokens per name instead of ~1.2k).
            "--strict-mcp-config", "--system-prompt", system, user
        ]
    }

    /// One launch. Nil on a spawn failure, a non-zero exit, an unusable answer, the timeout or cancellation.
    static func generate(
        _ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry, clock: any Clock<Duration> = ContinuousClock()
    ) async -> GeneratedName? {
        await run(
            ProcessConfiguration(
                executable: request.binary,
                arguments: arguments(model: request.model, task: request.task, instructions: request.instructions),
                environment: request.environment, currentDirectory: request.directory
            ),
            timeout: timeout, registry: registry, clock: clock, parse: NameNormalizer.parse(oneShotOutput:)
        )
    }

    /// Judges whether `request.task`, a turn's final message, reads as finished work (#1014, `TurnOutcomePrompt`): the
    /// naming one-shot's launch with the outcome prompt. `request.instructions` is not used. Nil like `generate`.
    static func judgeFinished(
        _ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry, clock: any Clock<Duration> = ContinuousClock()
    ) async -> Bool? {
        await run(
            ProcessConfiguration(
                executable: request.binary,
                arguments: arguments(
                    model: request.model, system: TurnOutcomePrompt.system, user: TurnOutcomePrompt.user(finalMessage: request.task)
                ),
                environment: request.environment, currentDirectory: request.directory
            ),
            timeout: timeout, registry: registry, clock: clock
        ) { line in NameNormalizer.resultText(oneShotOutput: line).flatMap(TurnOutcomePrompt.verdict) }
    }

    /// Ends the process group and waits until it is empty (and unregistered). In a task of its own: a cancelled caller's
    /// sleeps end at once, which would SIGKILL the leader and return before a dying grandchild had left the group.
    @discardableResult
    private static func end(_ process: ManagedProcess) async -> Termination {
        await Task { await process.terminate(grace: terminateGrace) }.value
    }

    /// One launch, its stdout lines read by `parse` (last line first: the answer is one JSON line, anything else on stdout,
    /// a warning, is skipped).
    private static func run<Answer>(
        _ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry, clock: any Clock<Duration>,
        parse: (Data) -> Answer?
    ) async -> Answer? {
        guard let lines = await output(of: configuration, timeout: timeout, registry: registry, clock: clock) else { return nil }
        for line in lines.reversed() {
            if let answer = parse(line) { return answer }
        }
        logger.info("claude one-shot gave no usable answer")
        return nil
    }

    /// The launch's stdout lines once it exited 0; nil on a spawn failure, a non-zero exit, the timeout or cancellation.
    private static func output(
        of configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry, clock: any Clock<Duration>
    ) async -> [Data]? {
        guard !Task.isCancelled else { return nil }
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, maxLineLength: maxOutputBytes, registry: registry)
        } catch {
            logger.info("Couldn't start \(configuration.executable.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        process.closeInput()
        enum Outcome: Sendable {
            case output([Data])
            case stopped
        }
        // Whichever comes first: stdout ending (the process is done), the deadline, or cancellation (which ends the sleep).
        let outcome = await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                var lines: [Data] = []
                var bytes = 0
                for await output in process.output {
                    guard case .line(let line) = output else { continue }
                    bytes += line.count
                    guard bytes <= maxOutputBytes else { break }
                    lines.append(line)
                }
                return .output(lines)
            }
            group.addTask {
                try? await clock.sleep(for: timeout)
                return .stopped
            }
            let first = await group.next() ?? .stopped
            if case .stopped = first {
                // Ends stdout, so the reader returns and the group can finish.
                await end(process)
            }
            group.cancelAll()
            return first
        }
        // Always: the process (and anything it spawned) is gone before this returns, even after a clean exit.
        let termination = await end(process)
        guard case .output(let lines) = outcome, !Task.isCancelled else {
            logger.info("claude one-shot stopped (timeout or cancelled)")
            return nil
        }
        guard termination == .exited(0) else {
            // stderr can echo the prompt (the person's text): private, and cut short.
            let stderr = String(process.stderrText.prefix(500))
            logger.info("claude one-shot ended \(String(describing: termination), privacy: .public): \(stderr, privacy: .private)")
            return nil
        }
        return lines
    }
}
