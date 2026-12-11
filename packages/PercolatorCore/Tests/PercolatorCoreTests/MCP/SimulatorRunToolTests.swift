import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit

/// `simulator_run` (#1368) over `MCPServer` with a scripted context: step order, targets read from a fresh tree,
/// stop-on-failure with the step named, waits on a `ManualClock`, strict step checks (nothing sent on a bad step).
@Suite(.timeLimit(.minutes(1))) struct SimulatorRunToolTests {
    static let device = SimulatorDevice(
        udid: "AAAA-1", name: "iPhone 18 Pro", runtime: "iOS 27.0", state: .booted, isAvailable: true, ownedBySession: true)

    static let email = SimulatorUIElement(role: "TextField", label: "Email", identifier: "login.email", x: 0.25, y: 0.125, w: 0.5, h: 0.25, enabled: true)
    static let signIn = SimulatorUIElement(role: "Button", label: "Sign In", identifier: "login.submit", x: 0.25, y: 0.5, w: 0.5, h: 0.25, enabled: true)
    static let login = SimulatorUITree(width: 402, height: 874, elements: [email, signIn])
    static let welcome = SimulatorUITree(width: 402, height: 874, elements: [
        SimulatorUIElement(role: "StaticText", label: "Welcome", x: 0, y: 0, w: 1, h: 0.1, enabled: true),
    ])

    private static func context() async -> FakeToolContext {
        let context = FakeToolContext()
        await context.setDevices([device])
        return context
    }

    /// The tool with a test clock and no real pauses.
    private static func harness(_ context: FakeToolContext, clock: ManualClock = ManualClock(), limit: Duration = SimulatorTools.runLimit) -> MCPHarness {
        MCPHarness(registry: ToolRegistry([SimulatorTools.makeRun(clock: clock, sleep: { _ in }, limit: limit)]), context: context)
    }

    private static func steps(_ steps: String, extra: String = "") -> String {
        #"{"steps": [\#(steps)]\#(extra)}"#
    }

    private static func tap(_ x: Double, _ y: Double) -> FakeToolContext.SimulatorCall {
        .touch("AAAA-1", [SimulatorTouch(phase: .down, x: x, y: y, pointer: 0), SimulatorTouch(phase: .up, x: x, y: y, pointer: 0)])
    }

    @Test func aFlowRunsInOrderAndEndsWithTheTree() async throws {
        let context = await Self.context()
        await context.queueTrees([Self.login, Self.login, Self.welcome, Self.welcome])
        await context.setTree(Self.welcome)
        let harness = Self.harness(context)
        let result = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"""
            {"action": "type", "label": "Email", "text": "a@b.c"},
            {"action": "tap", "id": "login.submit"},
            {"action": "wait", "label": "Welcome"},
            {"action": "assert", "label": "Sign In", "absent": true},
            {"action": "button", "button": "home"}
            """#))
        #expect(result.isError == false)
        #expect(result.text == """
            Ran 5 steps on AAAA-1.
            1. type 5 characters into "Email": ok
            2. tap id "login.submit": ok
            3. wait until "Welcome" is present (5 s): ok
            4. check "Sign In" is absent: ok
            5. press home: ok
            \(SimulatorFormat.uiTree(Self.welcome))
            """)
        #expect(await context.deviceCalls == [
            .uiTree("AAAA-1"), Self.tap(0.5, 0.25), .text("AAAA-1", "a@b.c", []),
            .uiTree("AAAA-1"), Self.tap(0.5, 0.625),
            .uiTree("AAAA-1"), .uiTree("AAAA-1"), .button("AAAA-1", .home), .uiTree("AAAA-1"),
        ])
        await harness.finish()
    }

    @Test func theFirstFailingStepStopsTheRunAndNamesIt() async throws {
        let context = await Self.context()
        await context.setTree(Self.login)
        let harness = Self.harness(context)
        let result = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"""
            {"action": "tap", "x": 0.5, "y": 0.5}, {"action": "tap", "label": "Nope"}, {"action": "button", "button": "lock"}
            """#))
        #expect(result.isError == true)
        #expect(result.text == """
            Step 2 of 3 failed on AAAA-1.
            1. tap (0.500,0.500): ok
            2. tap "Nope": failed: no element "Nope" on screen
            3. press lock: not run
            \(SimulatorFormat.uiTree(Self.login))
            """)
        // The tree the failing step read is the answer's: no second read, nothing after.
        #expect(await context.deviceCalls == [Self.tap(0.5, 0.5), .uiTree("AAAA-1")])
        await harness.finish()
    }

    @Test func aSharedLabelFailsListingTheMatchesAndRoleOrIndexPicksOne() async throws {
        let link = SimulatorUIElement(role: "Link", label: "Sign In", x: 0, y: 0.75, w: 0.25, h: 0.25, enabled: true)
        let context = await Self.context()
        await context.setTree(SimulatorUITree(width: 402, height: 874, elements: [Self.signIn, link]))
        let harness = Self.harness(context)
        let ambiguous = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "tap", "label": "Sign In"}"#))
        #expect(ambiguous.isError == true)
        #expect(ambiguous.text?.contains("""
            1. tap "Sign In": failed: 2 elements match "Sign In": pass role or index (0-1)
               [0] \(SimulatorFormat.element(Self.signIn))
               [1] \(SimulatorFormat.element(link))
            """) == true, "\(ambiguous.text ?? "")")
        #expect(await context.deviceCalls == [.uiTree("AAAA-1")])

        let picked = await harness.callTool(id: 2, "simulator_run", arguments: Self.steps(#"""
            {"action": "tap", "label": "Sign In", "role": "Link"}, {"action": "tap", "label": "Sign In", "index": 0}
            """#))
        #expect(picked.isError == false, "\(picked.text ?? "")")
        #expect(picked.text?.contains("1. tap \"Sign In\" (Link): ok\n2. tap \"Sign In\" #0: ok") == true)
        #expect(await context.deviceCalls.filter { if case .touch = $0 { true } else { false } } == [Self.tap(0.125, 0.875), Self.tap(0.5, 0.625)])

        let outOfRange = await harness.callTool(id: 3, "simulator_run", arguments: Self.steps(#"{"action": "tap", "label": "Sign In", "index": 2}"#))
        #expect(outOfRange.text?.contains("failed: only 2 elements match \"Sign In\" #2; index 2 is out of range") == true, "\(outOfRange.text ?? "")")
        await harness.finish()
    }

    @Test func aDisabledTargetFailsWithoutATap() async throws {
        var disabled = Self.signIn
        disabled.enabled = false
        let context = await Self.context()
        await context.setTree(SimulatorUITree(width: 402, height: 874, elements: [disabled]))
        let harness = Self.harness(context)
        let result = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "tap", "id": "login.submit"}"#))
        #expect(result.isError == true)
        #expect(result.text?.contains(#"1. tap id "login.submit": failed: id "login.submit" is disabled: it can't be tapped"#) == true, "\(result.text ?? "")")
        #expect(await context.deviceCalls == [.uiTree("AAAA-1")])
        await harness.finish()
    }

    /// Labels match as the tree prints them: whitespace runs and line breaks as one space.
    @Test func labelsMatchExactlyUpToWhitespace() async throws {
        let wrapped = SimulatorUIElement(role: "Button", label: "Save\n  draft", x: 0, y: 0, w: 0.2, h: 0.2, enabled: true)
        let context = await Self.context()
        await context.setTree(SimulatorUITree(width: 402, height: 874, elements: [wrapped]))
        let harness = Self.harness(context)
        #expect(await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "tap", "label": "Save draft"}"#)).isError == false)
        let partial = await harness.callTool(id: 2, "simulator_run", arguments: Self.steps(#"{"action": "tap", "label": "Save"}"#))
        #expect(partial.isError == true)
        let caseDiffers = await harness.callTool(id: 3, "simulator_run", arguments: Self.steps(#"{"action": "tap", "label": "save draft"}"#))
        #expect(caseDiffers.isError == true)
        await harness.finish()
    }

    /// Review: a label is matched as the tree prints it: format characters (bidi isolates iOS puts in localized
    /// strings) read as spaces, and a long label cut with "…" matches its element.
    @Test func labelsMatchAsTheTreePrintsThem() async throws {
        let isolated = SimulatorUIElement(role: "Button", label: "Delete \u{2068}Notes\u{2069}", x: 0, y: 0, w: 0.25, h: 0.25, enabled: true)
        let long = SimulatorUIElement(role: "Cell", label: String(repeating: "a", count: 150), identifier: "row \u{200B}1",
                                      x: 0, y: 0.5, w: 0.25, h: 0.25, enabled: true)
        let context = await Self.context()
        await context.setTree(SimulatorUITree(width: 402, height: 874, elements: [isolated, long]))
        let harness = Self.harness(context)
        let cut = String(repeating: "a", count: SimulatorFormat.maxLabelLength) + "…"
        let result = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"""
            {"action": "assert", "label": "Delete Notes"}, {"action": "assert", "label": "\#(cut)"}, {"action": "assert", "id": "row 1"}
            """#))
        #expect(result.isError == false, "\(result.text ?? "")")
        await harness.finish()
    }

    /// Review: a tree read failing during a wait (an app still starting) is "not yet", not the step's end.
    @Test func aWaitRidesOutAFailedRead() async throws {
        let context = await Self.context()
        await context.setTree(Self.welcome)
        await context.failNextSimulatorCall(ToolError("no frontmost app"))
        let clock = ManualClock()
        let harness = Self.harness(context, clock: clock)
        async let result = harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "wait", "label": "Welcome", "timeout": 2}"#, extra: #", "udid": "AAAA-1""#))
        await clock.waitForSleepers(1)
        clock.advance(by: SimulatorTools.runPollInterval)
        let answer = await result
        #expect(answer.isError == false, "\(answer.text ?? "")")
        #expect(await context.deviceCalls == [.uiTree("AAAA-1"), .uiTree("AAAA-1")])
        await harness.finish()
    }

    /// Review: a wait whose reads all fail times out naming the read error.
    @Test func aWaitWhoseReadsAllFailNamesTheError() async throws {
        let context = await Self.context()
        await context.fail(with: ToolError("accessibility timed out"))
        let clock = ManualClock()
        let harness = Self.harness(context, clock: clock)
        async let result = harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "wait", "label": "Welcome", "timeout": 0.5}"#, extra: #", "udid": "AAAA-1""#))
        for _ in 0..<2 {
            await clock.waitForSleepers(1)
            clock.advance(by: SimulatorTools.runPollInterval)
        }
        let answer = await result
        #expect(answer.isError == true)
        #expect(answer.text?.contains("failed: timed out after 0.5 s: accessibility timed out") == true, "\(answer.text ?? "")")
        await harness.finish()
    }

    @Test func aWaitPollsOnTheClockUntilItsCheckHolds() async throws {
        let context = await Self.context()
        await context.queueTrees([Self.login, Self.login])
        await context.setTree(Self.welcome)
        let clock = ManualClock()
        let harness = Self.harness(context, clock: clock)
        async let result = harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "wait", "label": "Welcome", "timeout": 2}"#))
        for _ in 0..<2 {
            await clock.waitForSleepers(1)
            clock.advance(by: SimulatorTools.runPollInterval)
        }
        let answer = await result
        #expect(answer.isError == false, "\(answer.text ?? "")")
        #expect(answer.text?.contains("1. wait until \"Welcome\" is present (2 s): ok") == true)
        // Three polls; the last one is the answer's tree (nothing acted since).
        #expect(await context.deviceCalls == Array(repeating: .uiTree("AAAA-1"), count: 3))
        #expect(answer.text?.hasSuffix(SimulatorFormat.uiTree(Self.welcome)) == true)
        await harness.finish()
    }

    @Test func aWaitTimesOutAndSaysWhatItLastSaw() async throws {
        let context = await Self.context()
        await context.setTree(Self.login)
        let clock = ManualClock()
        let harness = Self.harness(context, clock: clock)
        async let result = harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"""
            {"action": "wait", "label": "Email", "value": "a@b.c", "timeout": 1}, {"action": "button", "button": "home"}
            """#))
        for _ in 0..<4 {
            await clock.waitForSleepers(1)
            clock.advance(by: SimulatorTools.runPollInterval)
        }
        let answer = await result
        #expect(answer.isError == true)
        #expect(answer.text?.contains("""
            1. wait until "Email" has value "a@b.c" (1 s): failed: timed out after 1 s: "Email" has value "", not "a@b.c"
            2. press home: not run
            """) == true, "\(answer.text ?? "")")
        #expect(await context.deviceCalls == Array(repeating: .uiTree("AAAA-1"), count: 5))
        await harness.finish()
    }

    /// The run's own limit cuts a wait short and fails the steps still to come.
    @Test func theRunsTimeLimitEndsALongWait() async throws {
        let context = await Self.context()
        await context.setTree(Self.login)
        let clock = ManualClock()
        let harness = Self.harness(context, clock: clock, limit: .seconds(1))
        async let result = harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"""
            {"action": "wait", "label": "Welcome", "timeout": 30}, {"action": "button", "button": "home"}
            """#))
        for _ in 0..<4 {
            await clock.waitForSleepers(1)
            clock.advance(by: SimulatorTools.runPollInterval)
        }
        let answer = await result
        #expect(answer.isError == true)
        #expect(answer.text?.contains(#"failed: the run's 1 s time limit ran out while waiting: no element "Welcome" on screen"#) == true,
                "\(answer.text ?? "")")
        #expect(!(await context.deviceCalls.contains(.button("AAAA-1", .home))))
        await harness.finish()
    }

    @Test func assertChecksPresenceAbsenceAndValueOnce() async throws {
        var typed = Self.email
        typed.value = "a@b.c"
        let context = await Self.context()
        await context.setTree(SimulatorUITree(width: 402, height: 874, elements: [typed, Self.signIn]))
        let harness = Self.harness(context)
        let passing = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"""
            {"action": "assert", "label": "Email", "value": "a@b.c"}, {"action": "assert", "id": "login.submit"},
            {"action": "assert", "label": "Error", "absent": true}
            """#))
        #expect(passing.isError == false, "\(passing.text ?? "")")
        let present = await harness.callTool(id: 2, "simulator_run", arguments: Self.steps(#"{"action": "assert", "label": "Sign In", "absent": true}"#))
        #expect(present.text?.contains(#"failed: "Sign In" is on screen"#) == true, "\(present.text ?? "")")
        let missing = await harness.callTool(id: 3, "simulator_run", arguments: Self.steps(#"{"action": "assert", "label": "Welcome"}"#))
        #expect(missing.text?.contains(#"failed: no element "Welcome" on screen"#) == true, "\(missing.text ?? "")")
        await harness.finish()
    }

    /// A failing action ends the run; the answer's tree is read after the failure.
    @Test func anActionErrorEndsTheRunWithAFreshTree() async throws {
        let context = await Self.context()
        await context.setTree(Self.login)
        await context.failTouches([0], with: ToolError("the touch went nowhere"))
        let harness = Self.harness(context)
        let result = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"""
            {"action": "tap", "label": "Email"}, {"action": "type", "text": "x"}
            """#))
        #expect(result.isError == true)
        #expect(result.text?.contains("1. tap \"Email\": failed: the touch went nowhere\n2. type 1 character: not run") == true, "\(result.text ?? "")")
        #expect(await context.deviceCalls == [.uiTree("AAAA-1"), Self.tap(0.5, 0.25), .uiTree("AAAA-1")])
        await harness.finish()
    }

    @Test func aSwipeOnAnElementCrossesItsFrame() async throws {
        let list = SimulatorUIElement(role: "Table", label: "Rows", x: 0, y: 0.2, w: 1, h: 0.5, enabled: true)
        let context = await Self.context()
        await context.setTree(SimulatorUITree(width: 402, height: 874, elements: [list]))
        let harness = Self.harness(context)
        let result = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "swipe", "label": "Rows", "direction": "up"}"#))
        #expect(result.isError == false, "\(result.text ?? "")")
        let touches = await context.deviceCalls.compactMap { call -> SimulatorTouch? in
            if case .touch(_, let events) = call { events.first } else { nil }
        }
        let down = try #require(touches.first), up = try #require(touches.last)
        #expect(down.phase == .down && up.phase == .up)
        #expect(abs(down.x - 0.5) < 1e-9 && abs(down.y - 0.6) < 1e-9)
        #expect(abs(up.x - 0.5) < 1e-9 && abs(up.y - 0.3) < 1e-9)
        await harness.finish()
    }

    @Test func aScreenshotIsAddedOnlyWhenAsked() async throws {
        let context = await Self.context()
        await context.setTree(Self.login)
        await context.setPNG(SimulatorToolsTests.png(width: 4, height: 8))
        let harness = Self.harness(context)
        let plain = try #require(await harness.callToolResult(id: 1, "simulator_run", arguments: Self.steps(#"{"action": "button", "button": "home"}"#)))
        #expect(plain["content"]?.arrayValue?.count == 1)
        let shot = try #require(await harness.callToolResult(
            id: 2, "simulator_run", arguments: Self.steps(#"{"action": "button", "button": "home"}"#, extra: #", "screenshot": true"#)))
        #expect(shot["content"]?.arrayValue?.count == 2)
        #expect(shot["content"]?.arrayValue?.last?["type"]?.stringValue == "image")
        #expect(await context.deviceCalls.last == .screenshot("AAAA-1"))
        await harness.finish()
    }

    /// Every step is checked before anything is sent; the error names the step.
    @Test(arguments: [
        (#"{}"#, "steps is required"),
        (#"{"steps": []}"#, "at least one step"),
        (#"{"steps": "tap"}"#, "steps is required"),
        (#"{"steps": [3]}"#, "step 1: a step must be an object"),
        (#"{"steps": [{"label": "A"}]}"#, "step 1: action must be one of"),
        (#"{"steps": [{"action": "jump"}]}"#, "step 1: action must be one of"),
        (#"{"steps": [{"action": "tap", "label": "A", "colour": 1}]}"#, "step 1: Unknown argument"),
        (#"{"steps": [{"action": "tap", "text": "A"}]}"#, "step 1: Unknown argument \"text\""),
        (#"{"steps": [{"action": "tap"}]}"#, "step 1: tap needs label, id, or x and y"),
        (#"{"steps": [{"action": "tap", "label": "A", "x": 0.1, "y": 0.1}]}"#, "not both"),
        (#"{"steps": [{"action": "tap", "x": 1.5, "y": 0.1}]}"#, "x must be a number from 0 to 1"),
        (#"{"steps": [{"action": "tap", "label": "A", "id": "b"}]}"#, "pass label or id, not both"),
        (#"{"steps": [{"action": "tap", "label": ""}]}"#, "label must be 1 to 500 characters"),
        (#"{"steps": [{"action": "tap", "role": "Button", "x": 0.1, "y": 0.1}]}"#, "role and index go with label or id"),
        (#"{"steps": [{"action": "tap", "label": "A", "index": -1}]}"#, "index must be a whole number"),
        (#"{"steps": [{"action": "tap", "label": "A"}, {"action": "type"}]}"#, "step 2: type needs text, keys, or both"),
        (#"{"steps": [{"action": "type", "text": "é"}]}"#, "printable ASCII"),
        (#"{"steps": [{"action": "swipe", "label": "A"}]}"#, "needs direction"),
        (#"{"steps": [{"action": "swipe", "x1": 0, "y1": 0, "x2": 1, "y2": 1, "direction": "up"}]}"#, "direction goes with label or id"),
        (#"{"steps": [{"action": "swipe", "x1": 0, "y1": 0}]}"#, "x2 is required"),
        (#"{"steps": [{"action": "button", "button": "power"}]}"#, "button must be one of"),
        (#"{"steps": [{"action": "wait", "x": 0.1, "y": 0.1}]}"#, "Unknown argument"),
        (#"{"steps": [{"action": "wait"}]}"#, "wait needs label or id"),
        (#"{"steps": [{"action": "wait", "label": "A", "timeout": 31}]}"#, "timeout must be a number from 0 to 30"),
        (#"{"steps": [{"action": "assert", "label": "A", "timeout": 1}]}"#, "Unknown argument \"timeout\""),
        (#"{"steps": [{"action": "assert", "label": "A", "absent": true, "value": "x"}]}"#, "pass absent or value, not both"),
        (#"{"steps": [{"action": "wait", "label": "A", "absent": true, "index": 1}]}"#, "absent takes no index"),
        (#"{"steps": [{"action": "button", "button": "home"}], "screenshot": "yes"}"#, "screenshot must be true or false"),
    ])
    func aBadStepSendsNothing(arguments: String, error: String) async throws {
        let context = await Self.context()
        let harness = Self.harness(context)
        let result = await harness.callTool(id: 1, "simulator_run", arguments: arguments)
        #expect(result.isError == true)
        #expect(result.text?.contains(error) == true, "\(result.text ?? "")")
        #expect(await context.simulatorCalls.isEmpty, "\(arguments)")
        await harness.finish()
    }

    @Test func atMostThirtyTwoSteps() async throws {
        let context = await Self.context()
        let harness = Self.harness(context)
        let step = #"{"action": "button", "button": "home"}"#
        let tooMany = await harness.callTool(id: 1, "simulator_run", arguments: Self.steps(Array(repeating: step, count: 33).joined(separator: ",")))
        #expect(tooMany.text == "steps holds at most 32 steps")
        #expect(await context.simulatorCalls.isEmpty)
        let most = await harness.callTool(id: 2, "simulator_run", arguments: Self.steps(Array(repeating: step, count: 32).joined(separator: ",")))
        #expect(most.isError == false)
        await harness.finish()
    }
}
