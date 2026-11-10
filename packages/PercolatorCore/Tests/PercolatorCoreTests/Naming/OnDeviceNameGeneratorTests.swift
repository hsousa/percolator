import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// An on-device model under the test's control (the real one never runs in tests).
final class FakeOnDeviceModel: OnDeviceNameModel {
    enum Behavior: Sendable {
        case answer(OnDeviceNameAnswer)
        case fail
        /// Waits until cancelled, then throws `CancellationError`.
        case hang
        /// Takes this long whatever happens (a model that ignores cancellation).
        case stall(Duration)
    }

    struct Call: Equatable {
        var instructions: String
        var prompt: String
    }

    struct Failure: Error {}

    let isAvailable: Bool
    private let behavior: Behavior
    private let recorded = Mutex<[Call]>([])
    private let stallsDone = Mutex(0)

    init(available: Bool = true, _ behavior: Behavior) {
        isAvailable = available
        self.behavior = behavior
    }

    var calls: [Call] { recorded.withLock { $0 } }
    /// How many `.stall` calls have run their full duration.
    var stallsEnded: Int { stallsDone.withLock { $0 } }

    func respond(instructions: String, prompt: String) async throws -> OnDeviceNameAnswer {
        recorded.withLock { $0.append(Call(instructions: instructions, prompt: prompt)) }
        switch behavior {
        case .answer(let answer):
            return answer
        case .fail:
            throw Failure()
        case .hang:
            try await Task.sleep(for: .seconds(3600))
            throw Failure()
        case .stall(let duration):
            await Task.detached { try? await Task.sleep(for: duration) }.value
            stallsDone.withLock { $0 += 1 }
            throw Failure()
        }
    }

    /// Waits until `respond` has been called (the test's time limit bounds it).
    func waitForCall() async {
        #expect(await waitFor { !calls.isEmpty })
    }
}

@Suite(.timeLimit(.minutes(1))) struct OnDeviceNameGeneratorTests {
    static let answer = OnDeviceNameAnswer(title: "fix keychain launch crash.", branch: "Fix Keychain Launch Crash")

    private func generate(_ generator: OnDeviceNameGenerator, model: String = "apple", instructions: String? = "Prefer French.") async -> GeneratedName? {
        await generator.generate(task: "the app crashes when the keychain item is missing", instructions: instructions, model: model, provider: .claude, account: "work")
    }

    @Test func anAnswerIsNormalizedAndTheModelGetsTheRulesExamplesAndTask() async {
        let model = FakeOnDeviceModel(.answer(Self.answer))
        #expect(await generate(OnDeviceNameGenerator(model: model)) == GeneratedName(title: "Fix keychain launch crash", branch: "fix-keychain-launch-crash"))
        #expect(model.calls == [FakeOnDeviceModel.Call(
            instructions: NamingPrompt.onDeviceInstructions(instructions: "Prefer French."),
            prompt: "Task: the app crashes when the keychain item is missing"
        )])
        let instructions = model.calls.first?.instructions
        #expect(instructions?.contains("- branch: 2 to 5 lowercase words joined by hyphens") == true)
        #expect(instructions?.contains("Task: clean up\nTitle: Tidy Up Codebase\nBranch: tidy-up-codebase") == true)
        #expect(instructions?.contains("Prefer French.") == true)
        #expect(instructions?.contains("JSON") == false)
    }

    @Test func theTokenIsMatchedInAnyCaseAndOtherModelsAreNotItsToAnswer() async {
        for token in ["Apple", " APPLE "] {
            #expect(await generate(OnDeviceNameGenerator(model: FakeOnDeviceModel(.answer(Self.answer))), model: token) != nil, "\(token)")
        }
        let model = FakeOnDeviceModel(.answer(Self.answer))
        for other in ["haiku", "apple-intelligence", "", "-x"] {
            #expect(await generate(OnDeviceNameGenerator(model: model), model: other) == nil, "\(other)")
        }
        #expect(model.calls.isEmpty)
    }

    @Test func anUnavailableModelIsNeverAsked() async {
        let model = FakeOnDeviceModel(available: false, .answer(Self.answer))
        #expect(await generate(OnDeviceNameGenerator(model: model)) == nil)
        #expect(model.calls.isEmpty)
    }

    @Test func aThrowGivesNil() async {
        let model = FakeOnDeviceModel(.fail)
        #expect(await generate(OnDeviceNameGenerator(model: model)) == nil)
        #expect(model.calls.count == 1)
    }

    @Test func anAnswerThatNormalizesToNothingGivesNil() async {
        for answer in [
            OnDeviceNameAnswer(title: "  ", branch: "fix-it"), OnDeviceNameAnswer(title: "", branch: "fix-it"),
            OnDeviceNameAnswer(title: "Fix It", branch: " / "), OnDeviceNameAnswer(title: "\"\"", branch: "")
        ] {
            #expect(await generate(OnDeviceNameGenerator(model: FakeOnDeviceModel(.answer(answer)))) == nil, "\(answer)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledBeforeItStartsAsksNothing() async {
        let model = FakeOnDeviceModel(.answer(Self.answer))
        let generator = OnDeviceNameGenerator(model: model)
        let task = Task {
            // Cancelled while waiting here, so `generate` starts already cancelled.
            try? await Task.sleep(for: .seconds(60))
            return await generator.generate(task: "t", instructions: nil, model: "apple", provider: .claude, account: nil)
        }
        task.cancel()
        #expect(await task.value == nil)
        #expect(model.calls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledWhileTheModelRunsGivesNil() async {
        let model = FakeOnDeviceModel(.hang)
        let generator = OnDeviceNameGenerator(model: model)
        let task = Task { await generator.generate(task: "t", instructions: nil, model: "apple", provider: .claude, account: nil) }
        await model.waitForCall()
        task.cancel()
        #expect(await task.value == nil)
    }

    /// A model that ignores cancellation doesn't hold naming past the timeout, and neither does the caller's cancellation.
    @Test(.timeLimit(.minutes(1)))
    func aStalledModelIsLeftBehindAtTheTimeout() async {
        // Shorter than the time limit: a generator that waited for the model would return (late), and the stall count
        // says it waited, instead of hanging the run.
        let stall = Duration.seconds(40)
        let stalled = FakeOnDeviceModel(.stall(stall))
        let clock = ManualClock()
        async let timedOut = generate(OnDeviceNameGenerator(model: stalled, timeout: .milliseconds(100), clock: clock))
        await stalled.waitForCall()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(100))
        #expect(await timedOut == nil)
        #expect(stalled.stallsEnded == 0)

        let model = FakeOnDeviceModel(.stall(stall))
        let generator = OnDeviceNameGenerator(model: model, timeout: .seconds(60), clock: ManualClock())
        let task = Task { await generator.generate(task: "t", instructions: nil, model: "apple", provider: .claude, account: nil) }
        await model.waitForCall()
        task.cancel()
        #expect(await task.value == nil)
        #expect(model.stallsEnded == 0)
    }

    @Test func theDefaultTimeoutIsTheOneShots() {
        #expect(OnDeviceNameGenerator(model: FakeOnDeviceModel(.fail)).timeout == ProviderNameGenerator.defaultTimeout)
    }

    @Test func theRouterSendsOnlyTheTokenOnDevice() async {
        let onDevice = StubGenerator(reply: GeneratedName(title: "On Device", branch: "on-device"))
        let fallback = StubGenerator(reply: GeneratedName(title: "One Shot", branch: "one-shot"))
        let router = NameGeneratorRouter(onDevice: onDevice, fallback: fallback)
        #expect(await router.generate(task: "t", instructions: "i", model: "Apple", provider: .claude, account: "a")?.title == "On Device")
        #expect(await router.generate(task: "t", instructions: "i", model: "haiku", provider: .codex, account: "a")?.title == "One Shot")
        #expect(await onDevice.calls == [StubGenerator.Call(task: "t", instructions: "i", model: "Apple", account: "a")])
        #expect(await fallback.calls == [StubGenerator.Call(task: "t", instructions: "i", model: "haiku", account: "a", provider: .codex)])
    }
}
