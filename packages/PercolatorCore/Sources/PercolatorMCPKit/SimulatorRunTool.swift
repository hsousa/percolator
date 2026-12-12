import Foundation
import PercolatorProtocol

/// `simulator_run` (#1368): an ordered list of steps on one simulator in one call, through the single-action paths
/// (`simulatorTouch`, `simulatorGesture`, `simulatorText`, `simulatorButton`, `simulatorUITree`), so the daemon's
/// allowlist and holds are the other tools'. Every step is checked before anything is sent; the run stops at the first
/// failing step and answers a line per step plus the UI tree at that point (or at the end).
extension SimulatorTools {
    static let maxRunSteps = 32
    /// The whole run's time limit: a step still running when it passes fails.
    static let runLimit: Duration = .seconds(60)
    static let defaultWaitSeconds = 5.0
    static let maxWaitSeconds = 30.0
    static let runPollInterval: Duration = .milliseconds(250)
    /// Between tapping a `type` step's field and typing (the keyboard comes up).
    static let focusSettle: Duration = .seconds(1)
    /// Longest label, id or role a step may name (the worker cuts text at 500 characters).
    static let maxTargetLength = 500
    /// Candidates an ambiguity failure lists.
    static let maxCandidates = 10

    static let run = makeRun(clock: ContinuousClock(), sleep: realSleep)

    /// `simulator_run` with its waits on `clock` and its gesture and focus pauses through `sleep` (tests).
    static func makeRun(clock: any Clock<Duration>, sleep: @escaping Sleeper, limit: Duration = runLimit) -> ToolDefinition {
        ToolDefinition(
            name: "simulator_run",
            description: """
                Run up to 32 steps on a booted simulator in one call, in order, then get its UI tree (as \
                simulator_ui_tree prints it). Each step is an object with an action: tap (an element, or x and y), type \
                (text and/or keys, into an element it taps first or the focused field), swipe (x1,y1,x2,y2, or an \
                element and a direction: up scrolls a list down), button (home, lock, volumeUp or volumeDown), wait (until an element is \
                present, absent, or has a value; timeout in seconds, default 5, at most 30) and assert (the same check, \
                once). An element is named by label or id (exact, from simulator_ui_tree), optionally narrowed by role, \
                and index (0-based, screen order) when several match; a label several elements share fails the step and \
                lists them. The UI tree is read fresh before each step naming an element. The run stops at the first \
                failing step (earlier steps are not undone) and names it; no step starts after 60 seconds and waits end \
                there. screenshot: true \
                adds a screenshot at the end.
                """,
            inputSchema: schema([
                "steps": .object([
                    "type": .string("array"), "minItems": .number(1), "maxItems": .number(Double(maxRunSteps)),
                    "items": stepSchema, "description": .string("The steps, run in order."),
                ]),
                "screenshot": .object(["type": .string("boolean"), "description": .string("Also capture the screen at the end (default false).")]),
                "udid": udidProperty,
            ], required: ["steps"])
        ) { arguments, context in
            let args = try Arguments(arguments, allowed: ["steps", "screenshot", "udid"])
            let steps = try RunStep.parse(args.values["steps"])
            let screenshot = try args.optionalBool("screenshot") ?? false
            let target = try await resolve(args, context)
            var runner = RunExecution(udid: target.udid, steps: steps, context: context, sleep: sleep)
            var result = try await runner.run(clock: clock, limit: limit)
            if screenshot {
                do {
                    let fit = ScreenshotFitter.fit(try await context.simulatorScreenshot(udid: target.udid))
                    result = ToolResult(text: result.text + "\nScreenshot attached\(fit.note).", isError: result.isError,
                                        images: [ToolImage(data: fit.png, mimeType: "image/png")])
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result = ToolResult(text: result.text + "\nNo screenshot: \(message(error))", isError: result.isError)
                }
            }
            let shared = await sharedLine(target, context)
            return ToolResult(text: result.text + shared, isError: result.isError, images: result.images)
        }
    }

    private static let stepSchema: JSONValue = .object([
        "type": .string("object"),
        "required": .array([.string("action")]),
        "properties": .object([
            "action": .object(["type": .string("string"), "enum": .array(RunStep.Action.allCases.map { .string($0.rawValue) })]),
            "label": .object(["type": .string("string"), "description": .string("An element's label, exactly as simulator_ui_tree shows it.")]),
            "id": .object(["type": .string("string"), "description": .string("An element's id (its accessibilityIdentifier).")]),
            "role": .object(["type": .string("string"), "description": .string("Only elements of this role (e.g. Button).")]),
            "index": .object(["type": .string("integer"), "minimum": .number(0), "description": .string("Which match, 0-based in screen order.")]),
            "x": fractionProperty("tap: horizontal 0-1."), "y": fractionProperty("tap: vertical 0-1."),
            "x1": fractionProperty("swipe start, horizontal 0-1."), "y1": fractionProperty("swipe start, vertical 0-1."),
            "x2": fractionProperty("swipe end, horizontal 0-1."), "y2": fractionProperty("swipe end, vertical 0-1."),
            "direction": .object(["type": .string("string"), "enum": .array(RunStep.Direction.allCases.map { .string($0.rawValue) }),
                                  "description": .string("swipe across the element: the way the finger moves.")]),
            "durationMs": .object(["type": .string("integer"), "minimum": .number(0), "maximum": .number(Double(maxSwipeMilliseconds))]),
            "text": .object(["type": .string("string"), "description": .string("type: what to type (ASCII).")]),
            "keys": .object(["type": .string("array"), "items": .object(["type": .string("string"), "enum": .array(keyNames.map { .string($0) })])]),
            "button": .object(["type": .string("string"), "enum": .array(SimulatorButton.allCases.map { .string($0.rawValue) })]),
            "absent": .object(["type": .string("boolean"), "description": .string("wait/assert: the element is not on screen.")]),
            "value": .object(["type": .string("string"), "description": .string("wait/assert: the element's value equals this.")]),
            "timeout": .object(["type": .string("number"), "minimum": .number(0), "maximum": .number(maxWaitSeconds),
                                "description": .string("wait: seconds (default 5).")]),
        ]),
    ])

    static func message(_ error: any Error) -> String {
        if let tool = error as? ToolError { return tool.message }
        if let wire = error as? ProtocolError { return wire.message }
        return "\(error)"
    }
}

/// How a step names an element.
struct RunTarget: Equatable {
    enum Key: Equatable {
        case label(String), id(String)
    }

    var key: Key
    var role: String?
    var index: Int?

    /// `"Email"`, `id "login.submit"`, then ` (Button)` and ` #1` when given.
    var description: String {
        var text = switch key {
        case .label(let label): "\"\(SimulatorFormat.sanitized(label, max: SimulatorFormat.maxLabelLength))\""
        case .id(let id): "id \"\(SimulatorFormat.sanitized(id, max: SimulatorFormat.maxLabelLength))\""
        }
        if let role { text += " (\(SimulatorFormat.sanitized(role, max: SimulatorFormat.maxRoleLength)))" }
        if let index { text += " #\(index)" }
        return text
    }

    func matches(_ element: SimulatorUIElement) -> Bool {
        if let role, element.role != role { return false }
        return switch key {
        case .label(let label): element.label.map { Self.same($0, label) } ?? false
        case .id(let id): element.identifier.map { Self.same($0, id) } ?? false
        }
    }

    /// Whether `given` names `text` as the tree prints it: both through `SimulatorFormat.sanitized` (whitespace, control
    /// and format runs as one space, the same escapes), and a text past `maxLabelLength` also by its printed cut ("…").
    static func same(_ text: String, _ given: String) -> Bool {
        let wanted = SimulatorFormat.sanitized(given, max: Int.max)
        return SimulatorFormat.sanitized(text, max: Int.max) == wanted
            || SimulatorFormat.sanitized(text, max: SimulatorFormat.maxLabelLength) == wanted
    }

    /// The one element this target names in `tree`, or why there isn't one.
    func resolve(in tree: SimulatorUITree) -> Result<SimulatorUIElement, RunFailure> {
        let matches = tree.elements.filter(matches)
        if let index {
            guard index < matches.count else {
                return .failure(RunFailure(matches.isEmpty ? notFound : "only \(matches.count) element\(matches.count == 1 ? "" : "s") match \(description); index \(index) is out of range"))
            }
            return .success(matches[index])
        }
        switch matches.count {
        case 0: return .failure(RunFailure(notFound))
        case 1: return .success(matches[0])
        default:
            var lines = ["\(matches.count) elements match \(description): pass role or index (0-\(matches.count - 1))"]
            lines += matches.prefix(SimulatorTools.maxCandidates).enumerated().map { "   [\($0.offset)] \(SimulatorFormat.element($0.element))" }
            if matches.count > SimulatorTools.maxCandidates { lines.append("   … \(matches.count - SimulatorTools.maxCandidates) more") }
            return .failure(RunFailure(lines.joined(separator: "\n")))
        }
    }

    var notFound: String { "no element \(description) on screen" }
}

/// Why a step failed (one or more lines).
struct RunFailure: Error, Equatable {
    var reason: String
    init(_ reason: String) { self.reason = reason }
}

/// A wait/assert condition.
enum RunCheck: Equatable {
    case present, absent, value(String)

    /// nil when `target` meets it in `tree`, else why not.
    func failure(_ target: RunTarget, in tree: SimulatorUITree) -> RunFailure? {
        switch self {
        case .present:
            // Present = at least one match (or more than `index`); several matches are no ambiguity here.
            let count = tree.elements.filter(target.matches).count
            guard count <= (target.index ?? 0) else { return nil }
            if case .failure(let failure) = target.resolve(in: tree) { return failure }
            return RunFailure(target.notFound)
        case .absent:
            let count = tree.elements.filter(target.matches).count
            return count > (target.index ?? 0) ? RunFailure("\(target.description) is on screen") : nil
        case .value(let expected):
            switch target.resolve(in: tree) {
            case .failure(let failure): return failure
            case .success(let element):
                let actual = element.value ?? ""
                guard !RunTarget.same(actual, expected) else { return nil }
                let shown = SimulatorFormat.sanitized(actual, max: SimulatorFormat.maxLabelLength)
                return RunFailure("\(target.description) has value \"\(shown)\", not \"\(SimulatorFormat.sanitized(expected, max: SimulatorFormat.maxLabelLength))\"")
            }
        }
    }

    var description: String {
        switch self {
        case .present: "is present"
        case .absent: "is absent"
        case .value(let value): "has value \"\(SimulatorFormat.sanitized(value, max: SimulatorFormat.maxLabelLength))\""
        }
    }
}

/// One checked step.
enum RunStep: Equatable {
    enum Action: String, CaseIterable { case tap, type, swipe, button, wait, assert }
    enum Direction: String, CaseIterable { case up, down, left, right }

    case tapElement(RunTarget)
    case tapPoint(x: Double, y: Double)
    case type(RunTarget?, text: String, keys: [String])
    case swipePoints(from: SimulatorPoint, to: SimulatorPoint, durationMs: Int)
    case swipeElement(RunTarget, Direction, durationMs: Int)
    case button(SimulatorButton)
    case wait(RunTarget, RunCheck, seconds: Double)
    case assert(RunTarget, RunCheck)

    /// The `steps` argument: 1...`maxRunSteps` objects, each checked strictly ("step N: …").
    static func parse(_ value: JSONValue?) throws -> [RunStep] {
        guard let array = value?.arrayValue else { throw ToolError("steps is required and must be an array of step objects") }
        guard !array.isEmpty else { throw ToolError("steps must hold at least one step") }
        guard array.count <= SimulatorTools.maxRunSteps else { throw ToolError("steps holds at most \(SimulatorTools.maxRunSteps) steps") }
        return try array.enumerated().map { offset, step in
            do {
                return try parse(step)
            } catch let error as ToolError {
                throw ToolError("step \(offset + 1): \(error.message)")
            }
        }
    }

    private static let targetKeys: Set<String> = ["label", "id", "role", "index"]

    private static func parse(_ value: JSONValue) throws -> RunStep {
        guard value.objectValue != nil else { throw ToolError("a step must be an object") }
        let action = try Arguments(value, allowed: Self.allKeys.union(["action"])).choice("action", of: Action.self)
        switch action {
        case .tap:
            let args = try Arguments(value, allowed: targetKeys.union(["action", "x", "y"]))
            let target = try Self.target(args)
            let hasPoint = args.values["x"] != nil || args.values["y"] != nil
            switch (target, hasPoint) {
            case (let target?, false): return .tapElement(target)
            case (nil, true): return .tapPoint(x: try args.fraction("x"), y: try args.fraction("y"))
            case (nil, false): throw ToolError("tap needs label, id, or x and y")
            case (_?, true): throw ToolError("tap takes label/id or x and y, not both")
            }
        case .type:
            let args = try Arguments(value, allowed: targetKeys.union(["action", "text", "keys"]))
            let text = try args.optionalString("text") ?? ""
            try SimulatorTools.validateText(text)
            let keys = try args.optionalStrings("keys") ?? []
            guard keys.count <= SimulatorTools.maxKeys else { throw ToolError("keys holds at most \(SimulatorTools.maxKeys) keys") }
            if let bad = keys.first(where: { !SimulatorTools.keyNames.contains($0) }) {
                throw ToolError("Unknown key \"\(SimulatorFormat.sanitized(bad, max: 40))\": keys must be among \(SimulatorTools.keyNames.joined(separator: ", "))")
            }
            guard !text.isEmpty || !keys.isEmpty else { throw ToolError("type needs text, keys, or both") }
            return .type(try Self.target(args), text: text, keys: keys)
        case .swipe:
            let args = try Arguments(value, allowed: targetKeys.union(["action", "x1", "y1", "x2", "y2", "direction", "durationMs"]))
            let duration = try args.integer("durationMs", in: 0...SimulatorTools.maxSwipeMilliseconds) ?? SimulatorTools.defaultSwipeMilliseconds
            let target = try Self.target(args)
            let hasPoints = ["x1", "y1", "x2", "y2"].contains { args.values[$0] != nil }
            switch (target, hasPoints) {
            case (let target?, false):
                guard args.values["direction"] != nil else { throw ToolError("swipe on an element needs direction (up, down, left or right)") }
                return .swipeElement(target, try args.choice("direction", of: Direction.self), durationMs: duration)
            case (nil, true):
                guard args.values["direction"] == nil else { throw ToolError("direction goes with label or id, not x1/y1/x2/y2") }
                return .swipePoints(from: SimulatorPoint(x: try args.fraction("x1"), y: try args.fraction("y1")),
                                    to: SimulatorPoint(x: try args.fraction("x2"), y: try args.fraction("y2")), durationMs: duration)
            case (nil, false): throw ToolError("swipe needs x1, y1, x2 and y2, or label/id and direction")
            case (_?, true): throw ToolError("swipe takes label/id and direction or x1/y1/x2/y2, not both")
            }
        case .button:
            let args = try Arguments(value, allowed: ["action", "button"])
            return .button(try args.choice("button", of: SimulatorButton.self))
        case .wait, .assert:
            var allowed = targetKeys.union(["action", "absent", "value"])
            if action == .wait { allowed.insert("timeout") }
            let args = try Arguments(value, allowed: allowed)
            guard let target = try Self.target(args) else { throw ToolError("\(action.rawValue) needs label or id") }
            let absent = try args.optionalBool("absent") ?? false
            let expected = try args.optionalString("value")
            if absent, expected != nil { throw ToolError("pass absent or value, not both") }
            if absent, target.index != nil { throw ToolError("absent takes no index: it means no element matches") }
            let check: RunCheck = absent ? .absent : expected.map(RunCheck.value) ?? .present
            guard action == .wait else { return .assert(target, check) }
            let seconds = try args.number("timeout", in: 0...SimulatorTools.maxWaitSeconds) ?? SimulatorTools.defaultWaitSeconds
            return .wait(target, check, seconds: seconds)
        }
    }

    /// Every key any step may hold (the first pass reads only `action`; each action then checks its own).
    private static let allKeys: Set<String> = targetKeys.union([
        "x", "y", "x1", "y1", "x2", "y2", "direction", "durationMs", "text", "keys", "button", "absent", "value", "timeout",
    ])

    /// label XOR id, with optional role and index; nil when neither is given (role/index alone refused).
    private static func target(_ args: Arguments) throws -> RunTarget? {
        let label = try args.optionalString("label"), id = try args.optionalString("id")
        let role = try args.optionalString("role")
        let index = try args.integer("index", in: 0...10_000)
        for (name, text) in [("label", label), ("id", id), ("role", role)] {
            guard let text else { continue }
            guard !text.isEmpty, text.count <= SimulatorTools.maxTargetLength else {
                throw ToolError("\(name) must be 1 to \(SimulatorTools.maxTargetLength) characters")
            }
        }
        switch (label, id) {
        case (let label?, nil): return RunTarget(key: .label(label), role: role, index: index)
        case (nil, let id?): return RunTarget(key: .id(id), role: role, index: index)
        case (_?, _?): throw ToolError("pass label or id, not both")
        case (nil, nil):
            guard role == nil, index == nil else { throw ToolError("role and index go with label or id") }
            return nil
        }
    }

    /// The step's line in the answer, without its number.
    var description: String {
        switch self {
        case .tapElement(let target): return "tap \(target.description)"
        case .tapPoint(let x, let y): return "tap (\(SimulatorFormat.number(x)),\(SimulatorFormat.number(y)))"
        case .type(let target, let text, let keys):
            var parts: [String] = []
            if !text.isEmpty { parts.append("type \(text.count) character\(text.count == 1 ? "" : "s")") }
            if !keys.isEmpty { parts.append("press \(keys.joined(separator: ", "))") }
            return parts.joined(separator: " and ") + (target.map { " into \($0.description)" } ?? "")
        case .swipePoints(let from, let to, _):
            return "swipe (\(SimulatorFormat.number(from.x)),\(SimulatorFormat.number(from.y))) to (\(SimulatorFormat.number(to.x)),\(SimulatorFormat.number(to.y)))"
        case .swipeElement(let target, let direction, _): return "swipe \(direction.rawValue) on \(target.description)"
        case .button(let button): return "press \(button.rawValue)"
        case .wait(let target, let check, let seconds):
            return "wait until \(target.description) \(check.description) (\(SimulatorFormat.degrees(seconds)) s)"
        case .assert(let target, let check): return "check \(target.description) \(check.description)"
        }
    }
}

/// A point 0-1 of the screen.
struct SimulatorPoint: Equatable {
    var x: Double
    var y: Double
}

/// One `simulator_run` call's execution: steps in order, the tree it last read (reused as the failure's tree when the
/// step failed on it).
struct RunExecution {
    let udid: String
    let steps: [RunStep]
    let context: any ToolContext
    let sleep: SimulatorTools.Sleeper
    private var lastTree: SimulatorUITree?

    init(udid: String, steps: [RunStep], context: any ToolContext, sleep: @escaping SimulatorTools.Sleeper) {
        self.udid = udid
        self.steps = steps
        self.context = context
        self.sleep = sleep
    }

    mutating func run<C: Clock<Duration>>(clock: C, limit: Duration) async throws -> ToolResult {
        let deadline = clock.now.advanced(by: limit)
        var lines: [String] = []
        for (offset, step) in steps.enumerated() {
            let number = offset + 1
            lastTree = nil
            let failure: RunFailure?
            if clock.now.duration(to: deadline) <= .zero {
                failure = RunFailure(limitReason(limit))
            } else {
                do {
                    try await perform(step, clock: clock, deadline: deadline, limit: limit)
                    failure = nil
                } catch let stepFailure as RunFailure {
                    failure = stepFailure
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    failure = RunFailure(stepMessage(error))
                    lastTree = nil
                }
            }
            if let failure {
                lines.append("\(number). \(step.description): failed: \(failure.reason)")
                lines += steps[(offset + 1)...].enumerated().map { "\(number + 1 + $0.offset). \($0.element.description): not run" }
                let header = "Step \(number) of \(steps.count) failed on \(udid)."
                return ToolResult(text: ([header] + lines + [await treeText()]).joined(separator: "\n"), isError: true)
            }
            lines.append("\(number). \(step.description): ok")
        }
        let header = "Ran \(steps.count) step\(steps.count == 1 ? "" : "s") on \(udid)."
        return ToolResult(text: ([header] + lines + [await treeText()]).joined(separator: "\n"))
    }

    private func limitReason(_ limit: Duration) -> String {
        "the run's \(limit.components.seconds) s time limit ran out"
    }

    /// The tree at this point: the one the last step read when nothing acted since, else a fresh read; a read error
    /// becomes a line.
    private mutating func treeText() async -> String {
        if let lastTree { return SimulatorFormat.uiTree(lastTree) }
        do {
            return SimulatorFormat.uiTree(try await context.simulatorUITree(udid: udid))
        } catch {
            return "No UI tree: \(stepMessage(error))"
        }
    }

    private func stepMessage(_ error: any Error) -> String {
        SimulatorTools.isNoFrontmostApp(error) ? SimulatorTools.noFrontmostApp(udid) : SimulatorTools.message(error)
    }

    private mutating func readTree() async throws -> SimulatorUITree {
        let tree = try await context.simulatorUITree(udid: udid)
        lastTree = tree
        return tree
    }

    /// The element `target` names on a fresh tree, enabled (taps and swipes act on it).
    private mutating func element(_ target: RunTarget, enabledFor action: String) async throws -> SimulatorUIElement {
        let found = try target.resolve(in: try await readTree()).get()
        guard found.enabled else { throw RunFailure("\(target.description) is disabled: it can't be \(action)") }
        return found
    }

    /// Runs one step. An action (tap, type, swipe, button) forgets the tree it read: the screen may have changed, so the
    /// answer's tree is read again; a wait or assert leaves its last tree as the screen now.
    private mutating func perform<C: Clock<Duration>>(_ step: RunStep, clock: C, deadline: C.Instant, limit: Duration) async throws {
        try await act(step, clock: clock, deadline: deadline, limit: limit)
        switch step {
        case .wait, .assert: break
        default: lastTree = nil
        }
    }

    private mutating func act<C: Clock<Duration>>(_ step: RunStep, clock: C, deadline: C.Instant, limit: Duration) async throws {
        switch step {
        case .tapElement(let target):
            let point = SimulatorFormat.tapPoint(try await element(target, enabledFor: "tapped"))
            try await tap(point)
        case .tapPoint(let x, let y):
            try await tap(SimulatorPoint(x: x, y: y))
        case .type(let target, let text, let keys):
            if let target {
                try await tap(SimulatorFormat.tapPoint(try await element(target, enabledFor: "typed into")))
                try await sleep(SimulatorTools.focusSettle)
            }
            try await context.simulatorText(udid: udid, text: text, keys: keys)
        case .swipePoints(let from, let to, let duration):
            try await swipe(from: from, to: to, durationMs: duration)
        case .swipeElement(let target, let direction, let duration):
            let found = try await element(target, enabledFor: "swiped")
            let (from, to) = Self.swipeEnds(across: found, direction)
            try await swipe(from: from, to: to, durationMs: duration)
        case .button(let button):
            try await context.simulatorButton(udid: udid, name: button)
        case .wait(let target, let check, let seconds):
            let wanted = Duration.milliseconds(Int((seconds * 1000).rounded()))
            let left = clock.now.duration(to: deadline)
            let timeout = min(wanted, left)
            var last: RunFailure?
            // A failed read (an app still starting) is "not yet": the timeout names it when nothing else came after.
            let met = try await BrowserPageTools.poll(clock: clock, timeout: timeout, interval: SimulatorTools.runPollInterval) {
                do {
                    last = check.failure(target, in: try await readTree())
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    last = RunFailure(stepMessage(error))
                    lastTree = nil
                }
                return last == nil
            }
            guard !met else { return }
            let why = last?.reason ?? target.notFound
            if wanted > left { throw RunFailure("\(limitReason(limit)) while waiting: \(why)") }
            throw RunFailure("timed out after \(SimulatorFormat.degrees(seconds)) s: \(why)")
        case .assert(let target, let check):
            if let failure = check.failure(target, in: try await readTree()) { throw failure }
        }
    }

    private func tap(_ point: SimulatorPoint) async throws {
        try await context.simulatorTouch(udid: udid, events: [
            SimulatorTouch(phase: .down, x: point.x, y: point.y, pointer: 0), SimulatorTouch(phase: .up, x: point.x, y: point.y, pointer: 0),
        ])
    }

    private func swipe(from: SimulatorPoint, to: SimulatorPoint, durationMs: Int) async throws {
        let batches = SimulatorTools.swipeBatches(from: (from.x, from.y), to: (to.x, to.y), durationMs: durationMs)
        let spacing = Duration.milliseconds(durationMs) / (batches.count - 2)
        try await context.simulatorGesture(udid: udid, batches: batches, spacing: spacing, sleep: sleep)
    }

    /// A swipe across the middle 60% of the element's frame, the way `direction` says the finger moves.
    static func swipeEnds(across element: SimulatorUIElement, _ direction: RunStep.Direction) -> (SimulatorPoint, SimulatorPoint) {
        let center = SimulatorFormat.tapPoint(element)
        let low = { (start: Double, length: Double) in min(max(start + 0.2 * length, 0), 1) }
        let high = { (start: Double, length: Double) in min(max(start + 0.8 * length, 0), 1) }
        return switch direction {
        case .up: (SimulatorPoint(x: center.x, y: high(element.y, element.h)), SimulatorPoint(x: center.x, y: low(element.y, element.h)))
        case .down: (SimulatorPoint(x: center.x, y: low(element.y, element.h)), SimulatorPoint(x: center.x, y: high(element.y, element.h)))
        case .left: (SimulatorPoint(x: high(element.x, element.w), y: center.y), SimulatorPoint(x: low(element.x, element.w), y: center.y))
        case .right: (SimulatorPoint(x: low(element.x, element.w), y: center.y), SimulatorPoint(x: high(element.x, element.w), y: center.y))
        }
    }
}
