import Foundation
import os
import PercolatorProtocol
import Synchronization

/// The Codex naming one-shot (#305, spec §2 "One-shot"): a short-lived `codex app-server` in the daemon home under the
/// request's environment (a Codex account's `CODEX_HOME` included), one ephemeral read-only thread with the naming prompt
/// as `baseInstructions` and no approvals, one low-effort turn whose answer `outputSchema` holds to `{title, branch}`.
/// The answer is the last `agentMessage` `item/completed` text, used only once `turn/completed` says `completed`. The
/// whole run (spawn, `initialize`, both requests, the turn) is bounded by `timeout` (`CodexAppServer.run`'s deadline),
/// and the app-server is always gone when this returns.
enum CodexNameOneShot {
    /// How often the body checks whether the turn has ended.
    static let pollInterval: Duration = .milliseconds(50)
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    /// `<binary> app-server --listen stdio://` in the request's directory with its (final) environment.
    static func configuration(for request: NameRequest) -> ProcessConfiguration {
        ProcessConfiguration(
            executable: request.binary, arguments: ["app-server", "--listen", "stdio://"], environment: request.environment,
            currentDirectory: request.directory
        )
    }

    static func threadStartParams(_ request: NameRequest) -> [String: JSONValue] {
        [
            "cwd": .string(request.directory.path), "model": .string(request.model), "ephemeral": .bool(true),
            "sandbox": .string("read-only"), "approvalPolicy": .string("never"), "approvalsReviewer": .string(CodexWire.approvalsReviewer),
            "baseInstructions": .string(NamingPrompt.system),
        ]
    }

    static let outputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object(["title": .object(["type": .string("string")]), "branch": .object(["type": .string("string")])]),
        "required": .array([.string("title"), .string("branch")]),
        "additionalProperties": .bool(false),
    ])

    static func turnStartParams(threadID: String, request: NameRequest) -> [String: JSONValue] {
        [
            "threadId": .string(threadID),
            "input": .array([.object([
                "type": .string("text"), "text": .string(NamingPrompt.user(task: request.task, instructions: request.instructions)),
            ])]),
            "effort": .string("low"), "outputSchema": outputSchema,
        ]
    }

    /// What the notifications said so far.
    private struct Turn {
        var answer: String?
        /// `turn/completed`'s `turn.status` ("" when absent); nil until it came.
        var status: String?
    }

    /// One launch. Nil on a spawn or `initialize` failure, an error answer, a turn that didn't complete, an unusable
    /// answer, Codex exiting, the timeout or cancellation. `clock` times `timeout` (tests drive it).
    static func generate(
        _ request: NameRequest, configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry,
        clock: any Clock<Duration> = ContinuousClock()
    ) async -> GeneratedName? {
        let turn = Mutex(Turn())
        let hook: CodexAppServer.NotificationHook = { method, params in
            switch method {
            case "item/completed":
                guard params["item"]?["type"]?.stringValue == "agentMessage", let text = params["item"]?["text"]?.stringValue else { return }
                turn.withLock { $0.answer = text }
            case "turn/completed":
                let status = params["turn"]?["status"]?.stringValue ?? ""
                turn.withLock { $0.status = status }
            default:
                return
            }
        }
        let answer = await CodexAppServer.run(
            configuration, timeout: timeout, deadline: timeout, registry: registry, clock: clock, onNotification: hook
        ) { server -> String? in
            guard let started = await server.request(CodexWire.threadStart, params: threadStartParams(request)),
                  let threadID = started["thread"]?["id"]?.stringValue
            else { return nil }
            guard await server.request(CodexWire.turnStart, params: turnStartParams(threadID: threadID, request: request)) != nil else {
                return nil
            }
            while true {
                if case let .ended(answer) = outcome(turn.withLock { $0 }) { return answer }
                if server.hasExited {
                    // The reader runs the hook before it marks the exit: a `turn/completed` read just before Codex exited
                    // is there now.
                    if case let .ended(answer) = outcome(turn.withLock { $0 }) { return answer }
                    return nil
                }
                guard !server.hasExpired else { return nil }
                do { try await Task.sleep(for: pollInterval) } catch { return nil }
            }
        }
        guard let answer, !Task.isCancelled else {
            logger.info("codex naming one-shot gave no answer (failure, timeout or cancelled)")
            return nil
        }
        guard let name = parse(answer) else {
            logger.info("codex naming one-shot gave no usable name")
            return nil
        }
        return name
    }

    private enum Outcome {
        case running
        /// The turn ended: its answer, nil unless it completed.
        case ended(String?)
    }

    private static func outcome(_ seen: Turn) -> Outcome {
        guard let status = seen.status else { return .running }
        guard status == "completed" else {
            logger.info("codex naming turn ended \(status, privacy: .public)")
            return .ended(nil)
        }
        return .ended(seen.answer)
    }

    /// The `{title, branch}` object in the answer (bare under `outputSchema`; a fence or prose around it is tolerated),
    /// normalized; nil for anything else or a field that normalizes to nothing.
    static func parse(_ answer: String) -> GeneratedName? {
        guard let open = answer.firstIndex(of: "{"), let close = answer.lastIndex(of: "}"), open < close,
              let object = try? JSONDecoder().decode(JSONValue.self, from: Data(answer[open ... close].utf8)),
              let title = object["title"]?.stringValue, let branch = object["branch"]?.stringValue
        else { return nil }
        return NameNormalizer.generated(title: title, branch: branch)
    }
}
