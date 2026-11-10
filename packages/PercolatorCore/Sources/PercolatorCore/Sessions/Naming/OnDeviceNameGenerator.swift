import Foundation
import FoundationModels
import os
import PercolatorProtocol
import Synchronization

/// A title and branch exactly as an on-device model gave them (normalized afterwards by `NameNormalizer`).
struct OnDeviceNameAnswer: Equatable, Sendable {
    var title: String
    var branch: String
}

/// The on-device language model `OnDeviceNameGenerator` asks; the seam its tests use (a fake, never the real model).
protocol OnDeviceNameModel: Sendable {
    /// Whether the model can answer now (Apple Intelligence on, model downloaded).
    var isAvailable: Bool { get }
    /// One answer in a fresh session with `instructions`. Throws on any failure; cancelling the caller should end it.
    func respond(instructions: String, prompt: String) async throws -> OnDeviceNameAnswer
}

/// Names a session with Apple's on-device model (FoundationModels) for the reserved model token `apple`
/// (`sessions.autoName.model`, any case); nil for any other model, so `NameGeneratorRouter` sends those to `ProviderNameGenerator`.
/// No account, no tokens, nothing leaves the Mac. The rules and examples are the one-shot's (`NamingPrompt`), as session
/// instructions; the prompt is the task. Unavailable, a throw, the timeout, cancellation or an answer that normalizes to
/// nothing gives nil (one `naming` info line, never the prompt). The model's task is not waited for after the timeout
/// or cancellation (it is cancelled), so a model that ignores cancellation can't hold naming up.
struct OnDeviceNameGenerator: NameGenerating {
    static let token = "apple"
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    let model: any OnDeviceNameModel
    let timeout: Duration
    /// Times `timeout`.
    let clock: any Clock<Duration>

    init(
        model: any OnDeviceNameModel = SystemOnDeviceNameModel(), timeout: Duration = ProviderNameGenerator.defaultTimeout,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.clock = clock
        self.model = model
        self.timeout = timeout
    }

    /// Whether `model` (a configured entry) is the on-device token.
    static func handles(_ model: String) -> Bool {
        model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == token
    }

    func generate(task: String, instructions: String?, model name: String, provider: ProviderID, account: AccountID?) async -> GeneratedName? {
        guard Self.handles(name), !Task.isCancelled else { return nil }
        guard model.isAvailable else {
            Self.logger.info("on-device model unavailable; no on-device name")
            return nil
        }
        let outcome = await Self.firstOutcome(
            model: model, instructions: NamingPrompt.onDeviceInstructions(instructions: instructions),
            prompt: NamingPrompt.onDevicePrompt(task: task), timeout: timeout, clock: clock
        )
        guard !Task.isCancelled else {
            Self.logger.info("on-device naming cancelled")
            return nil
        }
        switch outcome {
        case .answer(let answer):
            if let name = NameNormalizer.generated(title: answer.title, branch: answer.branch) { return name }
            Self.logger.info("on-device model gave no usable name")
        case .failed(let reason):
            // The error can quote the person's text (a guardrail refusal): private.
            Self.logger.info("on-device naming failed: \(reason, privacy: .private)")
        case .timedOut:
            Self.logger.info("on-device naming timed out")
        case .cancelled:
            Self.logger.info("on-device naming cancelled")
        }
        return nil
    }

    enum Outcome: Sendable {
        case answer(OnDeviceNameAnswer)
        case failed(String)
        case timedOut
        case cancelled
    }

    /// Whichever comes first: the model's answer (or throw), the deadline, or the caller's cancellation. The model's
    /// task is cancelled on the way out but never awaited.
    private static func firstOutcome(
        model: any OnDeviceNameModel, instructions: String, prompt: String, timeout: Duration, clock: any Clock<Duration>
    ) async -> Outcome {
        let first = FirstOutcome()
        let work = Task {
            do {
                first.finish(.answer(try await model.respond(instructions: instructions, prompt: prompt)))
            } catch {
                first.finish(Task.isCancelled ? .cancelled : .failed(String(describing: error)))
            }
        }
        let timer = Task {
            try? await clock.sleep(for: timeout)
            first.finish(.timedOut)
        }
        let outcome = await withTaskCancellationHandler {
            await first.wait()
        } onCancel: {
            first.finish(.cancelled)
        }
        work.cancel()
        timer.cancel()
        return outcome
    }
}

/// The first `finish` wins; `wait` returns it (at once when it already happened).
private final class FirstOutcome: Sendable {
    private struct State {
        var outcome: OnDeviceNameGenerator.Outcome?
        var continuation: CheckedContinuation<OnDeviceNameGenerator.Outcome, Never>?
    }

    private let state = Mutex(State())

    func finish(_ outcome: OnDeviceNameGenerator.Outcome) {
        let waiting = state.withLock { state -> CheckedContinuation<OnDeviceNameGenerator.Outcome, Never>? in
            guard state.outcome == nil else { return nil }
            state.outcome = outcome
            defer { state.continuation = nil }
            return state.continuation
        }
        waiting?.resume(returning: outcome)
    }

    func wait() async -> OnDeviceNameGenerator.Outcome {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> OnDeviceNameGenerator.Outcome? in
                if let outcome = state.outcome { return outcome }
                state.continuation = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

/// Sends the on-device token to `onDevice` and every other model to `fallback` (`ProviderNameGenerator`); `SessionNamer` tries
/// each configured model through it in order.
struct NameGeneratorRouter: NameGenerating {
    let onDevice: any NameGenerating
    let fallback: any NameGenerating

    func generate(task: String, instructions: String?, model: String, provider: ProviderID, account: AccountID?) async -> GeneratedName? {
        let generator = OnDeviceNameGenerator.handles(model) ? onDevice : fallback
        return await generator.generate(task: task, instructions: instructions, model: model, provider: provider, account: account)
    }
}

/// What the on-device model fills in (guided generation).
@Generable
struct OnDeviceSessionName {
    @Guide(description: "3 to 5 words in Title Case, starting with a verb that names the outcome; a noun phrase for a question")
    var title: String
    @Guide(description: "2 to 5 lowercase words joined by hyphens, the gist of the title; no prefix, slashes or issue numbers")
    var branch: String
}

/// `SystemLanguageModel.default` through a fresh `LanguageModelSession` per name.
struct SystemOnDeviceNameModel: OnDeviceNameModel {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    /// Whether the model can answer now, without logging (`host.settings`' `appleModelAvailable`, read per hello).
    static var availableNow: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    var isAvailable: Bool {
        switch SystemLanguageModel.default.availability {
        case .available:
            return true
        case .unavailable(let reason):
            Self.logger.info("on-device model unavailable: \(String(describing: reason), privacy: .public)")
            return false
        }
    }

    func respond(instructions: String, prompt: String) async throws -> OnDeviceNameAnswer {
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: prompt, generating: OnDeviceSessionName.self)
        return OnDeviceNameAnswer(title: response.content.title, branch: response.content.branch)
    }
}
