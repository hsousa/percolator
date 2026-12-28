import Foundation
import PercolatorClient
import PercolatorProtocol

/// The simulator tools (#291): see, touch and type into an iOS simulator of this Mac, shown in the session's simulator
/// tab. Coordinates are normalised 0–1 of the displayed screen (origin top left), the space `simulator_ui_tree` prints.
/// Every argument is checked here (a bad one never reaches the daemon); the daemon validates again and its refusal is the
/// tool's error text. `udid` is optional everywhere but `simulator_close` (a shutdown is never guessed): omitted = the
/// session checkout's current simulator (#1256: the own one `simulator_open` opened last, else the one booted own one;
/// #1017), never another session's; with the host's isolation off, the one booted simulator.
public enum SimulatorTools {
    public static let all: [ToolDefinition] = [
        list, open, close, screenshot, tap, swipe, type, button, uiTree, run, settings, app, fold, rotate, recover, erase, keep, services,
    ]

    static let maxTextLength = 1000
    static let maxKeys = 100
    static let keyNames = ["return", "delete", "tab", "escape", "space", "left", "right", "up", "down"]
    static let defaultSwipeMilliseconds = 300
    static let maxSwipeMilliseconds = 5000
    /// Moves between a swipe's down and up: about one per 20 ms, at least 2, at most 60.
    static func swipeMoveCount(durationMs: Int) -> Int { min(60, max(2, durationMs / 20)) }
    static let maxValueLength = 2048
    static let maxUDIDLength = 64
    static let maxTypeLength = 100

    /// How a swipe waits between its batches (tests pass a no-op).
    typealias Sleeper = SimulatorSleeper
    static let realSleep: Sleeper = { try await Task.sleep(for: $0) }

    // MARK: tools

    static let list = ToolDefinition(
        name: "simulator_list",
        description: """
            List this Mac's iOS simulators, one per line: udid, name, (runtime), state (Booted, Shutdown, …), "(this \
            session)" on this session's own, "(this session, current)" on the one the other simulator tools use when udid \
            is omitted (the one simulator_open opened last). A session can own several, one per device type.
            """,
        inputSchema: schema([:])
    ) { arguments, context in
        _ = try Arguments(arguments, allowed: [])
        return ToolResult(text: SimulatorFormat.devices(try await context.simulators(), current: await context.currentSimulator()))
    }

    static let open = ToolDefinition(
        name: "simulator_open",
        description: """
            Boot an iOS simulator if it isn't booted (waits until it is), and show it in this Percolator session's \
            simulator tab next to the conversation. Returns the device line (udid, name, runtime, state). Without udid it \
            opens this session's current simulator, else its own default one, creating it if needed. For another device \
            (an iPhone Duo, an iPad, a standard iPhone next to a Duo), pass type: this session gets its own simulator of \
            that type, created when missing, cleaned up with the session, and its other simulators stay. Never create one \
            with simctl or take a udid from xcrun simctl list. The opened simulator of this session becomes current: the \
            other simulator tools use it when udid is omitted. Pass a udid only to use a simulator that isn't this \
            session's (the answer says when it is shared). Booting may take a while: if the answer says it is still \
            booting, call simulator_open again to keep waiting. Shows the tab to the person (reveal) unless reveal is false. \
            This session keeps one simulator tab: opening another device switches it to that device (the one it showed \
            stays booted). Pass new_tab true only to show two devices side by side.
            """,
        inputSchema: schema([
            "udid": udidProperty, "type": typeProperty, "reveal": WorkspaceTools.revealProperty, "new_tab": newTabProperty,
        ])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["udid", "type", "reveal", "new_tab"])
        let reveal = try args.optionalBool("reveal") ?? true
        let newTab = try args.optionalBool("new_tab") ?? false
        let target = try await openTarget(args, context)
        let opened = try await context.openSimulator(udid: target.udid, newTab: newTab)
        let owned = target.named ? await isOwned(target.udid, context) : target.owned
        if owned == true { await context.setCurrentSimulator(target.udid) }
        let note = reveal ? await WorkspaceTools.revealNote(.simulator(opened.tab), context: context) : ""
        let after = owned == true ? " \(nowCurrent)" : target.named && owned == false ? "\n" + sharedNote(target.udid) : ""
        let tab = WorkspaceTab.reference(.simulator(opened.tab))
        let switched = opened.replaced.map { replaced in
            " It showed \(replaced.udid) before" + (replaced.booted ? ", still booted (it shuts down on its own when idle; simulator_close only to free it now)." : ".")
        } ?? ""
        return ToolResult(text: "Opened \(SimulatorFormat.device(opened.device)), shown in this session's simulator tab (\(tab))\(note).\(switched)\(after)")
    }

    static let close = ToolDefinition(
        name: "simulator_close",
        description: """
            Shut an iOS simulator down and close this session's tabs showing it. udid is required (from simulator_list): \
            a simulator is never shut down by guess. A tab holding notes the person hasn't sent stays open. Returns a \
            confirmation line naming the tabs it closed.
            """,
        inputSchema: schema(["udid": closeUDIDProperty], required: ["udid"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["udid"])
        guard args.values["udid"] != nil else {
            throw ToolError("simulator_close needs the udid of the simulator to shut down (simulator_list lists them).")
        }
        let target = try await resolve(args, context)
        let udid = target.udid
        try await context.closeSimulator(udid: udid)
        return ToolResult(text: "Shut down \(udid).\(await closeTabs(udid: udid, context: context))\(await sharedLine(target, context))")
    }

    /// `simulator_close` closes this session's tabs on the device (#1350: a tab on a device the agent shut down is never
    /// reused). Best effort: the device is already shut down, so an unreadable session adds nothing and a failed close is
    /// a note, never a failure. Only this tool closes tabs: idle, over-cap and the person's shutdowns keep them.
    private static func closeTabs(udid: String, context: any ToolContext) async -> String {
        guard let session = try? await context.session() else { return "" }
        let tabs = (session.simulatorTabs ?? []).filter { $0.udid == udid }
        // #1648: the daemon refuses closing these; the person's words would go with the tab.
        let noted = tabs.filter { $0.noteCount != nil }.map { WorkspaceTab.reference(.simulator($0.id)) }
        let surfaces = tabs.filter { $0.noteCount == nil }.map { Surface.simulator($0.id) }
        var closed: [String] = []
        var left: [String] = []
        var failure = ""
        for surface in surfaces {
            do {
                // The layout each close leaves (an emptied region collapses once its last tab goes).
                let layout = try await context.session().effectiveLayout
                let ops = TabClose.ops(closing: surface, in: layout)
                guard !ops.isEmpty else { continue }
                try await context.closeTab(surface, ops: ops)
                closed.append(WorkspaceTab.reference(surface))
            } catch {
                left.append(WorkspaceTab.reference(surface))
                if failure.isEmpty { failure = ToolResult.failure(error).text }
            }
        }
        var note = closed.isEmpty ? "" : " Closed its \(named(closed))."
        if !noted.isEmpty {
            note += " Its \(named(noted)) stayed open: \(noted.count == 1 ? "it holds" : "they hold") notes the person hasn't sent. "
                + "Leave \(noted.count == 1 ? "it" : "them") open."
        }
        if !left.isEmpty {
            note += " Its \(named(left)) stayed open (\(failure)): close \(left.count == 1 ? "it" : "them") with workspace_close."
        }
        return note
    }

    /// "tab (simulator:a)" or "tabs (simulator:a, simulator:b)".
    private static func named(_ references: [String]) -> String {
        "\(references.count == 1 ? "tab" : "tabs") (\(references.joined(separator: ", ")))"
    }

    static let screenshot = ToolDefinition(
        name: "simulator_screenshot",
        description: """
            Capture a booted simulator's screen. Returns a PNG image (scaled down when large) and a line with its pixel size. \
            To tap something, prefer simulator_ui_tree's coordinates; on the image, x and y are fractions of its width and height.
            """,
        inputSchema: schema(["udid": udidProperty])
    ) { arguments, context in
        let target = try await resolve(try Arguments(arguments, allowed: ["udid"]), context)
        let udid = target.udid
        let fit = ScreenshotFitter.fit(try await context.simulatorScreenshot(udid: udid))
        return ToolResult(text: "Screenshot of \(udid)\(fit.note).\(await sharedLine(target, context))", images: [ToolImage(data: fit.png, mimeType: "image/png")])
    }

    static let tap = ToolDefinition(
        name: "simulator_tap",
        description: """
            Tap a booted simulator's screen at (x, y), fractions 0-1 of the screen with the origin top left (the tap=(x,y) \
            simulator_ui_tree prints). Returns a confirmation line; check the result with simulator_screenshot or \
            simulator_ui_tree.
            """,
        inputSchema: schema(["x": fractionProperty("Horizontal position, 0 (left) to 1 (right)."),
                             "y": fractionProperty("Vertical position, 0 (top) to 1 (bottom)."), "udid": udidProperty],
                            required: ["x", "y"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["x", "y", "udid"])
        let x = try args.fraction("x"), y = try args.fraction("y")
        let target = try await resolve(args, context)
        let udid = target.udid
        try await context.simulatorTouch(udid: udid, events: [
            SimulatorTouch(phase: .down, x: x, y: y, pointer: 0), SimulatorTouch(phase: .up, x: x, y: y, pointer: 0),
        ])
        return ToolResult(text: "Tapped (\(SimulatorFormat.number(x)), \(SimulatorFormat.number(y))) on \(udid).\(await sharedLine(target, context))")
    }

    static let swipe = makeSwipe(sleep: realSleep)

    /// `simulator_swipe` with its waits through `sleep` (tests).
    static func makeSwipe(sleep: @escaping Sleeper) -> ToolDefinition {
        ToolDefinition(
            name: "simulator_swipe",
            description: """
                Drag one finger across a booted simulator's screen from (x1, y1) to (x2, y2), fractions 0-1 with the origin \
                top left, over durationMs milliseconds (default 300, at most 5000). To scroll down a list (see what is below), \
                swipe upward, e.g. from y 0.7 to y 0.3. Returns a confirmation line.
                """,
            inputSchema: schema([
                "x1": fractionProperty("Start, horizontal 0-1."), "y1": fractionProperty("Start, vertical 0-1."),
                "x2": fractionProperty("End, horizontal 0-1."), "y2": fractionProperty("End, vertical 0-1."),
                "durationMs": .object(["type": .string("integer"), "minimum": .number(0),
                                       "maximum": .number(Double(maxSwipeMilliseconds)),
                                       "description": .string("How long the drag takes, in milliseconds (default 300).")]),
                "udid": udidProperty,
            ], required: ["x1", "y1", "x2", "y2"])
        ) { arguments, context in
            let args = try Arguments(arguments, allowed: ["x1", "y1", "x2", "y2", "durationMs", "udid"])
            let start = (x: try args.fraction("x1"), y: try args.fraction("y1"))
            let end = (x: try args.fraction("x2"), y: try args.fraction("y2"))
            let duration = try args.integer("durationMs", in: 0...maxSwipeMilliseconds) ?? defaultSwipeMilliseconds
            let target = try await resolve(args, context)
            let udid = target.udid
            try await performSwipe(udid: udid, from: start, to: end, durationMs: duration, context: context, sleep: sleep)
            let from = "(\(SimulatorFormat.number(start.x)), \(SimulatorFormat.number(start.y)))"
            let to = "(\(SimulatorFormat.number(end.x)), \(SimulatorFormat.number(end.y)))"
            return ToolResult(text: "Swiped from \(from) to \(to) over \(duration) ms on \(udid).\(await sharedLine(target, context))")
        }
    }

    /// The batches of one swipe: `[down]`, then each move alone, spaced evenly over `durationMs`, then `[up]` at the end
    /// point. A failure or cancellation after the down still lifts the finger (best effort, its own task) so the device
    /// never keeps a touch down; the first error is thrown.
    static func swipeBatches(from start: (x: Double, y: Double), to end: (x: Double, y: Double), durationMs: Int) -> [[SimulatorTouch]] {
        let moves = swipeMoveCount(durationMs: durationMs)
        var batches = [[SimulatorTouch(phase: .down, x: start.x, y: start.y, pointer: 0)]]
        for step in 1...moves {
            let t = Double(step) / Double(moves)
            batches.append([SimulatorTouch(phase: .move, x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t, pointer: 0)])
        }
        batches.append([SimulatorTouch(phase: .up, x: end.x, y: end.y, pointer: 0)])
        return batches
    }

    /// The whole swipe is one `simulatorGesture` (one input section in the context: nothing interleaves).
    private static func performSwipe(
        udid: String, from start: (x: Double, y: Double), to end: (x: Double, y: Double), durationMs: Int,
        context: any ToolContext, sleep: @escaping Sleeper
    ) async throws {
        let batches = swipeBatches(from: start, to: end, durationMs: durationMs)
        let spacing = Duration.milliseconds(durationMs) / (batches.count - 2)
        try await context.simulatorGesture(udid: udid, batches: batches, spacing: spacing, sleep: sleep)
    }

    static let type = ToolDefinition(
        name: "simulator_type",
        description: """
            Type into the focused field of a booted simulator (tap the field first): `text` (printable ASCII, tabs and \
            line breaks, at most 1000 characters), then press `keys` in order (return, delete, tab, escape, space, left, \
            right, up, down; at most 100). Returns a confirmation line.
            """,
        inputSchema: schema([
            "text": .object(["type": .string("string"), "description": .string("What to type (US keyboard, ASCII).")]),
            "keys": .object(["type": .string("array"),
                             "items": .object(["type": .string("string"), "enum": .array(keyNames.map { .string($0) })]),
                             "description": .string("Keys to press after the text, in order.")]),
            "udid": udidProperty,
        ])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["text", "keys", "udid"])
        let text = try args.optionalString("text") ?? ""
        try validateText(text)
        let keys = try args.optionalStrings("keys") ?? []
        guard keys.count <= maxKeys else { throw ToolError("keys holds at most \(maxKeys) keys") }
        if let bad = keys.first(where: { !keyNames.contains($0) }) {
            throw ToolError("Unknown key \"\(SimulatorFormat.sanitized(bad, max: 40))\": keys must be among \(keyNames.joined(separator: ", "))")
        }
        guard !text.isEmpty || !keys.isEmpty else { throw ToolError("Pass text to type, keys to press, or both") }
        let target = try await resolve(args, context)
        let udid = target.udid
        try await context.simulatorText(udid: udid, text: text, keys: keys)
        var parts: [String] = []
        if !text.isEmpty { parts.append("Typed \(text.count) character\(text.count == 1 ? "" : "s")") }
        if !keys.isEmpty { parts.append("\(parts.isEmpty ? "Pressed" : "pressed") \(keys.joined(separator: ", "))") }
        return ToolResult(text: parts.joined(separator: " and ") + " on \(udid).\(await sharedLine(target, context))")
    }

    /// The daemon's text rule: at most 1000 Characters of printable ASCII, `\t`, `\n`, `\r`, `\r\n`.
    static func validateText(_ text: String) throws {
        guard text.count <= maxTextLength else { throw ToolError("text holds at most \(maxTextLength) characters") }
        let allowed = text.allSatisfy { character in
            character == "\r\n" || character.unicodeScalars.allSatisfy { scalar in
                (0x20...0x7E).contains(scalar.value) || scalar == "\n" || scalar == "\r" || scalar == "\t"
            }
        }
        guard allowed else { throw ToolError("text can only hold printable ASCII characters, tabs and line breaks") }
    }

    static let button = ToolDefinition(
        name: "simulator_button",
        description: "Press a booted simulator's hardware button: home (go to the home screen), lock, volumeUp or volumeDown. Returns a confirmation line.",
        inputSchema: schema([
            "button": .object(["type": .string("string"), "enum": .array(SimulatorButton.allCases.map { .string($0.rawValue) }),
                               "description": .string("home, lock, volumeUp or volumeDown.")]),
            "udid": udidProperty,
        ], required: ["button"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["button", "udid"])
        let name = try args.choice("button", of: SimulatorButton.self)
        let target = try await resolve(args, context)
        let udid = target.udid
        try await context.simulatorButton(udid: udid, name: name)
        return ToolResult(text: "Pressed \(name.rawValue) on \(udid).\(await sharedLine(target, context))")
    }

    static let uiTree = ToolDefinition(
        name: "simulator_ui_tree",
        description: """
            Read the accessibility elements on a booted simulator's screen as text: a header with the screen size, then one \
            element per line, `role "label" value="…" id="…" tap=(x,y) frame=(x,y,w,h)`, all fractions 0-1 of the screen \
            (origin top left). Pass tap=(x,y) to simulator_tap, or a label or id to simulator_run. Cheaper than a screenshot for finding what to tap. It reads the \
            lit screen (a folded iPhone Duo's cover, an open one's inner screen) in the screenshot's space: a turned screen \
            whose app stayed upright shows it sideways in both.
            """,
        inputSchema: schema(["udid": udidProperty])
    ) { arguments, context in
        let target = try await resolve(try Arguments(arguments, allowed: ["udid"]), context)
        let udid = target.udid
        do {
            return ToolResult(text: SimulatorFormat.uiTree(try await context.simulatorUITree(udid: udid)) + (await sharedLine(target, context)))
        } catch let error where isNoFrontmostApp(error) {
            throw ToolError(noFrontmostApp(udid))
        }
    }

    /// The worker's "no frontmost app" refusal (seen live: a freshly created device's home screen answers it for ~15 s
    /// after `Booted`; the next reads list SpringBoard) as advice the agent can act on.
    static func noFrontmostApp(_ udid: String) -> String {
        """
        No app is in front on \(udid) yet (a just-booted simulator shows its home screen a few seconds after booting): \
        call simulator_ui_tree again shortly, launch an app with simulator_app, or look with simulator_screenshot.
        """
    }

    static func isNoFrontmostApp(_ error: any Error) -> Bool {
        let message = (error as? ToolError)?.message ?? (error as? ProtocolError)?.message
        return message == "no frontmost app"
    }

    static let settings = ToolDefinition(
        name: "simulator_settings",
        description: """
            Change a booted simulator's setting. Values: appearance light|dark; contentSize a content-size category \
            (extra-small … accessibility-extra-extra-extra-large); increaseContrast, reduceMotion, reduceTransparency, \
            buttonShapes, voiceOver on|off; colorFilter none|grayscale|protanopia|deuteranopia|tritanopia; liquidGlass \
            clear|tinted; locationSet "<latitude>,<longitude>"; locationClear (no value). Returns a confirmation line.
            """,
        inputSchema: schema([
            "setting": .object(["type": .string("string"), "enum": .array(SimulatorSetting.allCases.map { .string($0.rawValue) }),
                                "description": .string("Which setting.")]),
            "value": .object(["type": .string("string"), "description": .string("The new value (see the description).")]),
            "udid": udidProperty,
        ], required: ["setting"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["setting", "value", "udid"])
        let setting = try args.choice("setting", of: SimulatorSetting.self)
        let value = try args.optionalString("value") ?? ""
        guard value.utf8.count <= 256, !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw ToolError("value must be one short line")
        }
        guard setting == .locationClear || !value.isEmpty else { throw ToolError("value is required for \(setting.rawValue)") }
        let target = try await resolve(args, context)
        let udid = target.udid
        try await context.simulatorControl(udid: udid, setting: setting, value: value)
        let text = setting == .locationClear ? "Cleared the location" : "Set \(setting.rawValue) to \(value)"
        return ToolResult(text: "\(text) on \(udid).\(await sharedLine(target, context))")
    }

    static let app = ToolDefinition(
        name: "simulator_app",
        description: """
            Launch or terminate an app on a booted simulator by bundle id (com.example.App), or open a URL there \
            (openURL: a web page, or an app's deep link). Returns a confirmation line.
            """,
        inputSchema: schema([
            "action": .object(["type": .string("string"), "enum": .array(SimulatorAppAction.allCases.map { .string($0.rawValue) }),
                               "description": .string("launch, terminate (value = bundle id) or openURL (value = URL).")]),
            "value": .object(["type": .string("string"), "description": .string("The bundle id or URL.")]),
            "udid": udidProperty,
        ], required: ["action", "value"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["action", "value", "udid"])
        let action = try args.choice("action", of: SimulatorAppAction.self)
        let value = try args.string("value")
        guard !value.isEmpty, value.utf8.count <= maxValueLength,
              !value.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control }) else {
            throw ToolError(action == .openURL ? "value must be a URL (no spaces)" : "value must be a bundle id (no spaces)")
        }
        let target = try await resolve(args, context)
        let udid = target.udid
        try await context.simulatorApp(udid: udid, action: action, value: value)
        let verb = switch action {
        case .launch: "Launched"
        case .terminate: "Terminated"
        case .openURL: "Opened"
        }
        return ToolResult(text: "\(verb) \(value) on \(udid).\(await sharedLine(target, context))")
    }

    static let fold = ToolDefinition(
        name: "simulator_fold",
        description: """
            Fold or unfold a foldable simulator (iPhone Duo): pose open (180°, inner screen), half (90°) or closed (0°, cover \
            screen), or any hinge angle 0-180. Pass exactly one of pose or angle. Screenshots, simulator_ui_tree and taps \
            follow the lit screen: take a simulator_screenshot or simulator_ui_tree afterwards. Returns a confirmation \
            line. A simulator with one screen answers that it can't be folded.
            """,
        inputSchema: schema([
            "pose": .object(["type": .string("string"), "enum": .array(SimulatorFoldPose.allCases.map { .string($0.rawValue) }),
                             "description": .string("open (180°), half (90°) or closed (0°).")]),
            "angle": .object(["type": .string("number"), "minimum": .number(0), "maximum": .number(180),
                              "description": .string("Hinge angle in degrees, 0 (closed) to 180 (open).")]),
            "udid": udidProperty,
        ])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["pose", "angle", "udid"])
        let pose = try args.optionalChoice("pose", of: SimulatorFoldPose.self)
        let angle = try args.number("angle", in: 0...180)
        let target: Double
        switch (pose, angle) {
        case (let pose?, nil): target = pose.angle
        case (nil, let angle?): target = angle
        default: throw ToolError("pass exactly one of pose or angle")
        }
        let device = try await resolve(args, context)
        let udid = device.udid
        try await context.simulatorFold(udid: udid, angle: target)
        let degrees = SimulatorFormat.degrees(target)
        return ToolResult(text: "Folded \(udid) to \(degrees)°" + (pose.map { " (\($0.rawValue))." } ?? ".") + (await sharedLine(device, context)))
    }

    static let rotate = ToolDefinition(
        name: "simulator_rotate",
        description: """
            Rotate a booted simulator, as the simulator tab's rotate control does: to an orientation (portrait, \
            landscapeLeft = turned left from portrait, landscapeRight = turned right, portraitUpsideDown), or one turn \
            left or right. Pass exactly one of orientation or direction. Works on a foldable folded or open. Screenshots, \
            simulator_ui_tree and taps follow the rotated screen: take a simulator_screenshot or simulator_ui_tree \
            afterwards. Returns the orientation it landed in.
            """,
        inputSchema: schema([
            "orientation": .object(["type": .string("string"), "enum": .array(SimulatorOrientation.allCases.map { .string($0.rawValue) }),
                                    "description": .string("The orientation to turn to.")]),
            "direction": .object(["type": .string("string"), "enum": .array(SimulatorRotateDirection.allCases.map { .string($0.rawValue) }),
                                  "description": .string("One quarter turn: left (counter-clockwise) or right (clockwise).")]),
            "udid": udidProperty,
        ])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["orientation", "direction", "udid"])
        let orientation = try args.optionalChoice("orientation", of: SimulatorOrientation.self)
        let direction = try args.optionalChoice("direction", of: SimulatorRotateDirection.self)
        guard (orientation == nil) != (direction == nil) else { throw ToolError("pass exactly one of orientation or direction") }
        let target = try await resolve(args, context)
        let udid = target.udid
        let rotated = try await context.simulatorRotate(udid: udid, direction: direction, orientation: orientation)
        let picture = rotated.displayDegrees == rotated.orientation.degrees
            ? "" : " Its lit screen shows the picture turned \(rotated.displayDegrees)° clockwise."
        return ToolResult(text: "Rotated \(udid) to \(rotated.orientation.rawValue) (\(rotated.orientation.degrees)° clockwise from portrait).\(picture)"
            + (await sharedLine(target, context)))
    }

    static let recover = ToolDefinition(
        name: "simulator_recover",
        description: """
            Restart a simulator's helper process, as the simulator tab's Retry does. Use it when simulator tools keep \
            failing with "stopped after repeated crashes", or when accessibility settings read as unavailable after \
            Xcode changed. The device itself keeps running. Returns a confirmation line.
            """,
        inputSchema: schema(["udid": udidProperty])
    ) { arguments, context in
        let target = try await resolve(try Arguments(arguments, allowed: ["udid"]), context)
        try await context.simulatorRecover(udid: target.udid)
        return ToolResult(text: "Restarted the helper of \(target.udid).\(await sharedLine(target, context))")
    }

    static let erase = ToolDefinition(
        name: "simulator_erase",
        description: """
            Erase one of this session's simulators: shuts it down if it is booted, then deletes its apps, data and \
            settings (Erase All Content and Settings). Only a simulator of this session's own (simulator_list marks them) \
            can be erased. udid is required (from simulator_list): a simulator is never erased by guess. Call \
            simulator_open afterwards to boot it again. Returns a confirmation line.
            """,
        inputSchema: schema(["udid": eraseUDIDProperty], required: ["udid"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["udid"])
        guard let udid = try givenUDID(args) else {
            throw ToolError("simulator_erase needs the udid of the simulator to erase (simulator_list lists them).")
        }
        guard let device = try await context.simulators().first(where: { $0.udid == udid }) else {
            throw ToolError("No simulator \(udid) on this Mac: simulator_list lists them.")
        }
        guard device.ownedBySession == true else {
            throw ToolError("\(udid) isn't this session's own simulator: simulator_erase only erases one of this session's (simulator_list marks them).")
        }
        try await context.eraseSimulator(udid: udid)
        return ToolResult(text: "Erased \(udid): it is shut down with no apps or data. simulator_open boots it again.")
    }

    static let keep = ToolDefinition(
        name: "simulator_keep",
        description: """
            Keep a booted simulator running for a while. Percolator caps how many simulators stay booted and shuts down \
            idle ones, so call this when you leave something on a simulator for the person to look at later (results, a \
            screen to review). Not needed while the person is watching the simulator tab. A pin only extends how long a \
            simulator stays booted, never shortens it. Without udid it keeps every booted simulator of this session; pass a \
            udid (from simulator_list) for one. minutes is 1-120 (default 30; other values are clamped). Returns each \
            kept simulator's udid and the time it is kept until.
            """,
        inputSchema: schema([
            "udid": .object(["type": .string("string"), "description": .string(
                "The udid (from simulator_list) of the simulator to keep; omitted = every booted simulator of this session.")]),
            "minutes": .object(["type": .string("integer"), "minimum": .number(1), "maximum": .number(120),
                                "description": .string("How long to keep it booted, 1-120 minutes (default 30); other values are clamped.")]),
        ])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["udid", "minutes"])
        let udid = try givenUDID(args)
        let minutes = try args.integer("minutes", in: Int(Int32.min)...Int(Int32.max)).map { SimulatorKeep.clamped($0) }
        let kept = try await context.keepSimulator(udid: udid, minutes: minutes)
        guard !kept.devices.isEmpty else { return ToolResult(text: "No simulator was kept: none of this session's is booted.") }
        let lines = kept.devices.map { "Kept \($0.udid) booted until \($0.keptUntil.ISO8601Format())." }
        return ToolResult(text: lines.joined(separator: "\n"))
    }

    static let services = ToolDefinition(
        name: "simulator_services",
        description: """
            List or change which iOS background services this session's own simulators run without. Percolator's private \
            simulators run slimmed: groups of services (iCloud, Siri, HealthKit, widgets, ...) are off by default to save \
            memory, except those the project's entitlements need, so a test of another feature that needs one fails until the \
            project keeps it on. Without arguments it lists every group and subgroup (<group>.<name>) with on/off, the config \
            layer or entitlement that decided it, what stops working while it is off, and services other entitlements suggest \
            keeping. keep / off / default take service \
            ids: keep = keep running, off = turn off, default = back to what the entitlements and built-in defaults give; they are written to the \
            checkout's shared .percolator.json (simulators.services; commit it to share it). The answer says what changed \
            and when it applies: a shut-down simulator at its next boot; on a booted one, services turned on start right away \
            (any that can't start, and services turned off, wait for a reboot as soon as nothing uses it). To check what an \
            app needs without knowing service ids, pass requires with app feature ids (push, storekit, cloudkit, healthkit, \
            universal-links, ...; the plain list names them all): the answer says yes per feature, or no plus the service \
            ids to pass to keep. It never changes anything by itself.
            """,
        inputSchema: schema([
            "keep": serviceIDsProperty("Service ids to keep running (such as icloud or icloud.cloudkit)."),
            "off": serviceIDsProperty("Service ids to turn off."),
            "default": serviceIDsProperty("Service ids to set back to their default (removed from .percolator.json)."),
            "requires": serviceIDsProperty("App feature ids to check (such as push or universal-links): yes, or the ids to keep."),
        ])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["keep", "off", "default", "requires"])
        let requires = try args.optionalStrings("requires") ?? []
        var named: Set<String> = []
        for id in requires {
            guard !id.isEmpty, id.utf8.count <= maxServiceIDLength,
                  id.utf8.allSatisfy({ (0x61...0x7A).contains($0) || $0 == UInt8(ascii: "-") }) else {
                throw ToolError("requires must list app feature ids, such as push or universal-links")
            }
            guard named.insert(id).inserted else { throw ToolError("\(id) is named twice: pass each feature id once") }
        }
        var seen: Set<String> = []
        func ids(_ name: String) throws -> [String] {
            let list = try args.optionalStrings(name) ?? []
            for id in list {
                guard !id.isEmpty, id.utf8.count <= maxServiceIDLength,
                      id.utf8.allSatisfy({ (0x61...0x7A).contains($0) || $0 == UInt8(ascii: ".") }) else {
                    throw ToolError("\(name) must list service ids from simulator_services, such as icloud or icloud.cloudkit")
                }
                guard seen.insert(id).inserted else { throw ToolError("\(id) is named twice: pass each service id once") }
            }
            return list
        }
        var set: [String: Bool] = [:]
        for id in try ids("keep") { set[id] = true }
        for id in try ids("off") { set[id] = false }
        let unset = try ids("default")
        let state = try await context.simulatorServices(set: set, unset: unset, requires: requires)
        return ToolResult(text: SimulatorFormat.services(state, checked: !requires.isEmpty))
    }

    static let maxServiceIDLength = 64

    static func serviceIDsProperty(_ description: String) -> JSONValue {
        .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string(description)])
    }

    // MARK: device resolution

    /// What `simulator_open` adds when the opened device is this session's own (#1256).
    static let nowCurrent = "It is now this session's current simulator: the simulator tools use it when udid is omitted."

    /// The line an answer about a device that isn't this session's ends with (#1256).
    static func sharedNote(_ udid: String) -> String {
        """
        Note: \(udid) is a shared simulator, not this session's own: for a device of this session's, call simulator_open \
        with type (such as iPhone 17 Pro) instead of a udid.
        """
    }

    /// The device a call acts on: `named` by the agent (its ownership is looked up after the call, `sharedLine`), or
    /// resolved, then `owned` = this session's own with isolation on (`simulator_open` makes it current).
    struct Target: Equatable {
        var udid: String
        var named = false
        var owned = false
    }

    /// The `udid` argument, else the session's current simulator, else its one booted one (#1256); isolation off: the
    /// one booted simulator.
    static func resolve(_ args: Arguments, _ context: any ToolContext) async throws -> Target {
        if let udid = try givenUDID(args) { return Target(udid: udid, named: true) }
        let devices = try await context.simulators()
        guard try await context.simulatorIsolation() else { return Target(udid: try onlyBooted(devices)) }
        if let current = await current(devices, context) {
            guard current.state == .booted else {
                throw ToolError("""
                    This session's current simulator (\(current.udid)) isn't booted: call simulator_open without udid to boot \
                    it, or pass udid.
                    """)
            }
            return Target(udid: current.udid, owned: true)
        }
        guard let udid = try ownBooted(devices) else {
            throw ToolError("No simulator of this session is booted. Call simulator_open (no udid) to open this session's.")
        }
        await context.setCurrentSimulator(udid)
        return Target(udid: udid, owned: true)
    }

    /// `simulator_open`'s device: `type`'s own simulator (created when missing), the `udid` argument, the current one
    /// (whatever its state), the one booted own one, else the session's default-type one (#1256).
    static func openTarget(_ args: Arguments, _ context: any ToolContext) async throws -> Target {
        let udid = try givenUDID(args)
        if let type = try givenType(args) {
            guard udid == nil else { throw ToolError("pass udid or type, not both") }
            guard try await context.simulatorIsolation() else {
                throw ToolError("""
                    type needs simulator isolation (Settings > Simulators), which is off on this Mac: pass the udid of a \
                    simulator from simulator_list.
                    """)
            }
            return Target(udid: try await context.ensureSimulator(type: type).udid, owned: true)
        }
        if let udid { return Target(udid: udid, named: true) }
        let devices = try await context.simulators()
        guard try await context.simulatorIsolation() else { return Target(udid: try onlyBooted(devices)) }
        if let current = await current(devices, context) { return Target(udid: current.udid, owned: true) }
        if let udid = try ownBooted(devices) { return Target(udid: udid, owned: true) }
        return Target(udid: try await context.ensureSimulator(type: nil).udid, owned: true)
    }

    /// Whether a udid the agent named is this session's own (isolation on, listed); nil when unknown (isolation off,
    /// not listed, unreadable). Asked after the call succeeded: best effort, never fails it.
    private static func isOwned(_ udid: String, _ context: any ToolContext) async -> Bool? {
        guard (try? await context.simulatorIsolation()) == true, let devices = try? await context.simulators(),
              let device = devices.first(where: { $0.udid == udid }) else { return nil }
        return device.ownedBySession == true
    }

    /// What an answer about `target` ends with: a line break and `sharedNote` when the agent named a listed simulator
    /// that isn't this session's (#1256), else nothing.
    static func sharedLine(_ target: Target, _ context: any ToolContext) async -> String {
        guard target.named, await isOwned(target.udid, context) == false else { return "" }
        return "\n" + sharedNote(target.udid)
    }

    /// The current simulator when `devices` still lists it as this session's; otherwise it is forgotten.
    private static func current(_ devices: [SimulatorDevice], _ context: any ToolContext) async -> SimulatorDevice? {
        guard let udid = await context.currentSimulator() else { return nil }
        if let device = devices.first(where: { $0.udid == udid && $0.ownedBySession == true }) { return device }
        await context.setCurrentSimulator(nil)
        return nil
    }

    private static func givenUDID(_ args: Arguments) throws -> String? {
        guard let udid = try args.optionalString("udid") else { return nil }
        let allowed = udid.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == UInt8(ascii: "-")
        }
        guard !udid.isEmpty, udid.utf8.count <= maxUDIDLength, allowed else {
            throw ToolError("udid must be a simulator udid from simulator_list")
        }
        // Simulator udids and the daemon's tab records are uppercase: every later match is exact.
        return udid.uppercased()
    }

    /// `simulator_open`'s `type`, trimmed: one line of at most `maxTypeLength` bytes (xcslot judges the name).
    private static func givenType(_ args: Arguments) throws -> String? {
        guard let raw = try args.optionalString("type") else { return nil }
        let type = raw.trimmingCharacters(in: .whitespaces)
        guard !type.isEmpty, type.utf8.count <= maxTypeLength,
              !type.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.isWhitespace && $0 != " " })
        else { throw ToolError("type must be a device type name, such as iPhone Duo") }
        return type
    }

    /// The session's booted simulator; nil when none is, an error listing them when several are.
    private static func ownBooted(_ devices: [SimulatorDevice]) throws -> String? {
        let booted = devices.filter { $0.ownedBySession == true && $0.state == .booted }
        guard booted.count <= 1 else {
            throw ToolError("""
                \(booted.count) of this session's simulators are booted and none is current: pass udid, or call simulator_open \
                with one's udid or type to make it current.
                \(SimulatorFormat.devices(booted))
                """)
        }
        return booted.first?.udid
    }

    /// Isolation off: the one booted simulator on this Mac.
    private static func onlyBooted(_ devices: [SimulatorDevice]) throws -> String {
        let booted = devices.filter { $0.state == .booted }
        switch booted.count {
        case 0:
            throw ToolError("No simulator is booted. Call simulator_list to see the simulators, then simulator_open with one's udid.")
        case 1:
            return booted[0].udid
        default:
            let ids = booted.map(\.udid).joined(separator: ", ")
            throw ToolError("\(booted.count) simulators are booted (\(ids)): pass udid (simulator_list lists them).")
        }
    }

    // MARK: schema pieces

    static let udidProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string(
            """
            The simulator's udid from simulator_list; omitted = this session's own current simulator (the one \
            simulator_open opened last, else its one booted one; the one booted one when isolation is off). For another \
            device of this session's, call simulator_open with type rather than passing another simulator's udid.
            """),
    ])

    static let typeProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string("""
            A simulator device type name, such as iPhone Duo, iPhone 17 Pro or iPad Pro 13-inch (M5): opens this \
            session's own simulator of that type, created when missing. An unknown name answers with the valid ones.
            """),
    ])

    static let newTabProperty: JSONValue = .object([
        "type": .string("boolean"),
        "description": .string("""
            true: show the device in a tab of its own even when this session already has a simulator tab (two devices \
            side by side). Default false: the session's simulator tab switches to it.
            """),
    ])

    /// #1349: the tab `simulator_open` switches to `udid` instead of adding one: none while a tab already shows `udid`
    /// (it is reused) or no simulator tab is open; else the open tab on `current` (the device the agent last opened),
    /// else the last open one.
    static func tabToSwitch(in session: Session, to udid: String, current: String?) -> SimulatorTab? {
        let layout = session.effectiveLayout
        let open = (session.simulatorTabs ?? []).filter { layout.region(of: .simulator($0.id)) != nil }
        let same = { (a: String?, b: String) in a?.caseInsensitiveCompare(b) == .orderedSame }
        guard !open.contains(where: { same($0.udid, udid) }) else { return nil }
        return current.flatMap { current in open.last { same($0.udid, current) } } ?? open.last
    }

    static let closeUDIDProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string("The udid (from simulator_list) of the simulator to shut down."),
    ])

    static let eraseUDIDProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string("The udid (from simulator_list) of this session's simulator to erase."),
    ])

    static func fractionProperty(_ description: String) -> JSONValue {
        .object(["type": .string("number"), "minimum": .number(0), "maximum": .number(1), "description": .string(description)])
    }

    static func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var object: [String: JSONValue] = [
            "type": .string("object"), "properties": .object(properties), "additionalProperties": .bool(false),
        ]
        if !required.isEmpty { object["required"] = .array(required.map { .string($0) }) }
        return .object(object)
    }
}

/// How a `ToolContext` runs one gesture's batches (its `simulatorGesture`), inside whatever input section it holds.
public enum SimulatorGesture {
    /// Sends `batches` in order through `send(index, batch)`, `sleep(spacing)` before each batch after the second. Any
    /// error or cancellation lifts the finger with `lift(up at the last point sent)`, then the first error is thrown.
    /// `lift` must survive the caller's cancellation (send it from its own task).
    public static func perform(
        batches: [[SimulatorTouch]], spacing: Duration, sleep: SimulatorSleeper,
        isolation: isolated (any Actor)? = #isolation,
        send: (Int, [SimulatorTouch]) async throws -> Void, lift: (SimulatorTouch) async -> Void
    ) async throws {
        var last = batches.first?.first.map { (x: $0.x, y: $0.y) } ?? (x: 0, y: 0)
        do {
            for (index, batch) in batches.enumerated() {
                if index > 1 { try await sleep(spacing) }
                try Task.checkCancellation()
                try await send(index, batch)
                if let touch = batch.last { last = (touch.x, touch.y) }
            }
        } catch {
            await lift(SimulatorTouch(phase: .up, x: last.x, y: last.y, pointer: 0))
            throw error
        }
    }
}

/// A tool call's arguments, checked strictly: an object (or nothing), only the tool's own names, a JSON `null` = absent.
struct Arguments {
    let values: [String: JSONValue]

    init(_ arguments: JSONValue, allowed: Set<String>) throws {
        switch arguments {
        case .null: values = [:]
        case .object(let object): values = object.filter { $0.value != .null }
        default: throw ToolError("Arguments must be an object")
        }
        if let unknown = values.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw ToolError("Unknown argument \"\(SimulatorFormat.sanitized(unknown, max: 40))\"")
        }
    }

    func optionalString(_ name: String) throws -> String? {
        guard let value = values[name] else { return nil }
        guard let string = value.stringValue else { throw ToolError("\(name) must be a string") }
        return string
    }

    func optionalBool(_ name: String) throws -> Bool? {
        guard let value = values[name] else { return nil }
        guard let bool = value.boolValue else { throw ToolError("\(name) must be true or false") }
        return bool
    }

    func optionalObject(_ name: String) throws -> [String: JSONValue]? {
        guard let value = values[name] else { return nil }
        guard case .object(let object) = value else { throw ToolError("\(name) must be an object") }
        return object
    }

    func string(_ name: String) throws -> String {
        guard let string = try optionalString(name) else { throw ToolError("\(name) is required and must be a string") }
        return string
    }

    func optionalStrings(_ name: String) throws -> [String]? {
        guard let value = values[name] else { return nil }
        guard let array = value.arrayValue else { throw ToolError("\(name) must be an array of strings") }
        return try array.map {
            guard let string = $0.stringValue else { throw ToolError("\(name) must be an array of strings") }
            return string
        }
    }

    /// A required finite number in 0...1.
    func fraction(_ name: String) throws -> Double {
        guard let number = values[name]?.doubleValue else { throw ToolError("\(name) is required and must be a number from 0 to 1") }
        guard number.isFinite, (0...1).contains(number) else { throw ToolError("\(name) must be a number from 0 to 1") }
        return number
    }

    /// An optional finite number in `range`; `-0` comes back as `0` (never "-0°" or a signed angle downstream).
    func number(_ name: String, in range: ClosedRange<Double>) throws -> Double? {
        guard let value = values[name] else { return nil }
        guard let number = value.doubleValue, number.isFinite, range.contains(number) else {
            let low = SimulatorFormat.degrees(range.lowerBound)
            let high = SimulatorFormat.degrees(range.upperBound)
            throw ToolError("\(name) must be a number from \(low) to \(high)")
        }
        return number + 0
    }

    /// An optional string naming one of `Choice`'s cases (case-sensitive).
    func optionalChoice<Choice: RawRepresentable & CaseIterable>(_ name: String, of type: Choice.Type) throws -> Choice?
        where Choice.RawValue == String {
        guard values[name] != nil else { return nil }
        return try choice(name, of: type)
    }

    /// An optional whole number in `range`.
    func integer(_ name: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let value = values[name] else { return nil }
        guard let number = value.doubleValue, number.isFinite, number.rounded() == number,
              number >= Double(range.lowerBound), number <= Double(range.upperBound) else {
            throw ToolError("\(name) must be a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
        return Int(number)
    }

    /// A required string naming one of `Choice`'s cases (case-sensitive).
    func choice<Choice: RawRepresentable & CaseIterable>(_ name: String, of _: Choice.Type) throws -> Choice where Choice.RawValue == String {
        let names = Choice.allCases.map(\.rawValue).joined(separator: ", ")
        guard let raw = values[name]?.stringValue, let choice = Choice(rawValue: raw) else {
            throw ToolError("\(name) must be one of: \(names)")
        }
        return choice
    }
}

/// The named hinge poses of `simulator_fold`.
enum SimulatorFoldPose: String, CaseIterable {
    case open, half, closed

    var angle: Double {
        switch self {
        case .open: 180
        case .half: 90
        case .closed: 0
        }
    }
}
