import CoreGraphics
import Foundation
import Testing
@testable import PercolatorSimWorkerKit

struct FakeNode: AXNodeReading {
    var role: String
    var label: String?
    var value: String?
    var identifier: String?
    var frame: CGRect
    var enabled = true
    var children: [FakeNode] = []

    static func app(_ width: Double, _ height: Double, _ children: [FakeNode]) -> FakeNode {
        FakeNode(role: "AXApplication", label: "App", frame: CGRect(x: 0, y: 0, width: width, height: height), children: children)
    }

    static func button(_ label: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, enabled: Bool = true) -> FakeNode {
        FakeNode(role: "AXButton", label: label, frame: CGRect(x: x, y: y, width: w, height: h), enabled: enabled)
    }
}

private func close(_ element: UIElementSnapshot, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Bool {
    [abs(element.x - x), abs(element.y - y), abs(element.w - w), abs(element.h - h)].allSatisfy { $0 < 1e-9 }
}

@Suite(.timeLimit(.minutes(1))) struct UITreeNormalisationTests {
    /// Portrait app on a portrait device: points / app size.
    @Test func portraitIsPointsOverScreen() throws {
        let tree = try UITreeBuilder.build(root: FakeNode.app(400, 800, [.button("OK", 40, 80, 100, 40)]), orientation: .portrait)
        #expect(tree.width == 400 && tree.height == 800 && tree.app == "App")
        try #require(tree.elements.count == 1)
        #expect(close(tree.elements[0], 0.1, 0.1, 0.25, 0.05))
        #expect(tree.elements[0].role == "Button" && tree.elements[0].label == "OK" && tree.elements[0].value == nil)
    }

    /// An app that rotated with the device reports landscape points: already displayed space.
    @Test(arguments: [DeviceOrientation.landscapeRight, .landscapeLeft])
    func rotatedAppIsAlreadyDisplayed(orientation: DeviceOrientation) throws {
        let tree = try UITreeBuilder.build(root: FakeNode.app(800, 400, [.button("OK", 80, 40, 200, 20)]), orientation: orientation)
        #expect(tree.width == 800 && tree.height == 400)
        #expect(close(tree.elements[0], 0.1, 0.1, 0.25, 0.05))
    }

    /// A portrait-only app (frame stays portrait) on a turned device: portrait unit rect (0.1, 0.1, 0.25, 0.05) mapped
    /// into the displayed frame the client shows (inverse of `CoordinateMapper.map`).
    @Test(arguments: [
        (DeviceOrientation.landscapeRight, 0.85, 0.1, 0.05, 0.25, 800, 400),
        (.landscapeLeft, 0.1, 0.65, 0.05, 0.25, 800, 400),
        (.portraitUpsideDown, 0.65, 0.85, 0.25, 0.05, 400, 800),
    ])
    func portraitOnlyAppOnTurnedDevice(orientation: DeviceOrientation, x: Double, y: Double, w: Double, h: Double,
                                       width: Int, height: Int) throws {
        let tree = try UITreeBuilder.build(root: FakeNode.app(400, 800, [.button("OK", 40, 80, 100, 40)]), orientation: orientation)
        #expect(tree.width == width && tree.height == height)
        #expect(close(tree.elements[0], x, y, w, h), "\(tree.elements[0])")
    }

    /// #1255: the open iPhone Duo's inner screen reports its application frame as the portrait panel (669x951) while the
    /// app's own frames are in the landscape space the screen shows. The lit screen's own orientation is the content's:
    /// frames are already displayed, normalised over the turned panel, never turned again.
    @Test(arguments: [DeviceOrientation.landscapeRight, .landscapeLeft])
    func contentFollowingTheScreenIsAlreadyDisplayed(orientation: DeviceOrientation) throws {
        let root = FakeNode.app(669, 951, [.button("General", 95.1, 66.9, 190.2, 33.45)])
        let tree = try UITreeBuilder.build(root: root, orientation: orientation, contentFollows: true)
        #expect(tree.width == 951 && tree.height == 669)
        #expect(close(tree.elements[0], 0.1, 0.1, 0.2, 0.05), "\(tree.elements[0])")
    }

    /// Following content on an unturned screen is plain points over the screen.
    @Test func contentFollowingAPortraitScreenIsPointsOverScreen() throws {
        let tree = try UITreeBuilder.build(root: FakeNode.app(400, 800, [.button("OK", 40, 80, 100, 40)]), orientation: .portrait,
                                           contentFollows: true)
        #expect(tree.width == 400 && tree.height == 800)
        #expect(close(tree.elements[0], 0.1, 0.1, 0.25, 0.05))
    }

    /// A tap at a reported element's centre lands on the same portrait point the element occupies.
    @Test(arguments: DeviceOrientation.allCases)
    func unmapInvertsMap(orientation: DeviceOrientation) {
        for (u, v) in [(0.0, 0.0), (1.0, 0.0), (0.2, 0.7), (0.5, 0.5)] {
            let displayed = CoordinateMapper.unmap(u: u, v: v, orientation: orientation)
            let back = CoordinateMapper.map(x: displayed.x, y: displayed.y, orientation: orientation,
                                            screenSize: CGSize(width: 1, height: 1))
            #expect(abs(back.x - u) < 1e-12 && abs(back.y - v) < 1e-12)
        }
    }

    @Test func rootOriginIsSubtracted() throws {
        let root = FakeNode(role: "AXApplication", frame: CGRect(x: 10, y: 20, width: 100, height: 200),
                            children: [.button("A", 10, 20, 50, 100)])
        let tree = try UITreeBuilder.build(root: root, orientation: .portrait)
        #expect(close(tree.elements[0], 0, 0, 0.5, 0.5))
    }

    @Test func valuesRoundToFourDecimals() throws {
        let tree = try UITreeBuilder.build(root: FakeNode.app(3, 3, [.button("A", 1, 1, 1, 1)]), orientation: .portrait)
        #expect(tree.elements[0].x == 0.3333 && tree.elements[0].w == 0.3333)
    }
}

@Suite(.timeLimit(.minutes(1))) struct UITreeFilterTests {
    @Test func offscreenAndZeroSizeAreDroppedPartialIsClipped() throws {
        let children: [FakeNode] = [
            FakeNode.button("below", 0, 150, 10, 10),
            FakeNode.button("left", -50, 0, 20, 20),
            FakeNode.button("empty", 10, 10, 0, 10),
            FakeNode.button("half", -10, 0, 20, 20),
            FakeNode.button("nan", Double.nan, 0, 10, 10),
        ]
        let tree = try UITreeBuilder.build(root: FakeNode.app(100, 100, children), orientation: .portrait)
        #expect(tree.elements.map(\.label) == ["half"])
        #expect(close(tree.elements[0], 0, 0, 0.1, 0.2))
    }

    @Test func unlabelledContainersAreSkippedButTheirChildrenKept() throws {
        let group = FakeNode(role: "AXGroup", frame: CGRect(x: 0, y: 0, width: 100, height: 100),
                             children: [.button("inner", 0, 0, 10, 10)])
        let named = FakeNode(role: "AXGroup", label: "Toolbar", frame: CGRect(x: 0, y: 0, width: 100, height: 10))
        let text = FakeNode(role: "AXStaticText", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        let tree = try UITreeBuilder.build(root: FakeNode.app(100, 100, [group, named, text]), orientation: .portrait)
        #expect(tree.elements.map(\.role) == ["Button", "Group", "StaticText"])
        #expect(tree.elements.map(\.label) == ["inner", "Toolbar", nil])
    }

    /// #1368: the identifier rides along (cut like text, empty = nil); a container with one is a target, so it is kept.
    @Test func identifiersAreKeptAndKeepTheirContainers() throws {
        let form = FakeNode(role: "AXGroup", identifier: "login.form", frame: CGRect(x: 0, y: 0, width: 100, height: 50),
                            children: [FakeNode(role: "AXButton", label: "Go", identifier: "login.submit",
                                                frame: CGRect(x: 0, y: 0, width: 10, height: 10))])
        let blank = FakeNode(role: "AXButton", label: "Plain", identifier: "", frame: CGRect(x: 0, y: 60, width: 10, height: 10))
        let long = FakeNode(role: "AXButton", identifier: String(repeating: "i", count: 600),
                            frame: CGRect(x: 0, y: 80, width: 10, height: 10))
        let tree = try UITreeBuilder.build(root: FakeNode.app(100, 100, [form, blank, long]), orientation: .portrait)
        #expect(tree.elements.map(\.identifier) == ["login.form", "login.submit", nil, String(repeating: "i", count: 500) + "…"])
        #expect(tree.elements.map(\.role) == ["Group", "Button", "Button", "Button"])
    }

    @Test func offscreenParentsStillDescend() throws {
        let scroller = FakeNode(role: "AXButton", label: "far", frame: CGRect(x: 0, y: 500, width: 10, height: 10),
                                children: [.button("near", 0, 0, 10, 10)])
        let tree = try UITreeBuilder.build(root: FakeNode.app(100, 100, [scroller]), orientation: .portrait)
        #expect(tree.elements.map(\.label) == ["near"])
    }

    @Test func documentOrderDepthFirst() throws {
        let parent = FakeNode(role: "AXButton", label: "1", frame: CGRect(x: 0, y: 0, width: 10, height: 10),
                              children: [.button("2", 0, 0, 1, 1), .button("3", 0, 0, 1, 1)])
        let tree = try UITreeBuilder.build(root: FakeNode.app(100, 100, [parent, .button("4", 0, 0, 1, 1)]), orientation: .portrait)
        #expect(tree.elements.map(\.label) == ["1", "2", "3", "4"])
    }

    @Test func rolesLoseTheAXPrefixAndEmptyTextIsNil() throws {
        let node = FakeNode(role: "AXTextField", label: "", value: "typed", frame: CGRect(x: 0, y: 0, width: 1, height: 1),
                            enabled: false)
        let tree = try UITreeBuilder.build(root: FakeNode.app(10, 10, [node]), orientation: .portrait)
        #expect(tree.elements == [UIElementSnapshot(role: "TextField", label: nil, value: "typed", x: 0, y: 0, w: 0.1, h: 0.1,
                                                    enabled: false)])
        #expect(UITreeBuilder.role("") == "Unknown" && UITreeBuilder.role("Custom") == "Custom")
    }

    @Test func longTextIsCut() throws {
        let tree = try UITreeBuilder.build(root: FakeNode.app(10, 10, [.button(String(repeating: "x", count: 600), 0, 0, 1, 1)]),
                                           orientation: .portrait)
        #expect(tree.elements[0].label == String(repeating: "x", count: 500) + "…")
    }

    @Test func capsAt2000Elements() throws {
        let many = (0..<2500).map { FakeNode.button("\($0)", 0, 0, 1, 1) }
        let tree = try UITreeBuilder.build(root: FakeNode.app(10, 10, many), orientation: .portrait)
        #expect(tree.elements.count == 2000)
        #expect(tree.elements.last?.label == "1999")
        #expect(UITreeLimits.standard.maxElements == 2000)
    }

    @Test func visitAndDepthLimitsBoundTheWalk() throws {
        var chain = FakeNode.button("deep", 0, 0, 1, 1)
        for index in 0..<10 { chain = FakeNode(role: "AXButton", label: "\(index)", frame: chain.frame, children: [chain]) }
        let shallow = try UITreeBuilder.build(root: FakeNode.app(10, 10, [chain]), orientation: .portrait,
                                              limits: UITreeLimits(maxDepth: 3))
        #expect(shallow.elements.count == 3)
        let few = try UITreeBuilder.build(root: FakeNode.app(10, 10, [chain]), orientation: .portrait,
                                          limits: UITreeLimits(maxVisited: 2))
        #expect(few.elements.count == 2)
    }

    @Test func stopThrowsTimedOut() {
        #expect(throws: UITreeError.timedOut) {
            try UITreeBuilder.build(root: FakeNode.app(10, 10, [.button("a", 0, 0, 1, 1)]), orientation: .portrait) { true }
        }
    }

    @Test func emptyRootIsNoFrontmostApp() {
        #expect(throws: UITreeError.noFrontmostApp) {
            try UITreeBuilder.build(root: FakeNode.app(0, 0, []), orientation: .portrait)
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct UITreeReplyTests {
    @Test func resultIsWidthHeightAndAJSONArray() throws {
        let tree = UITreeSnapshot(width: 402, height: 874, elements: [
            UIElementSnapshot(role: "Button", label: "a/b", value: nil, x: 0.1, y: 0.2, w: 0.3, h: 0.4, enabled: true),
        ])
        let result = tree.result
        #expect(result["width"] == "402" && result["height"] == "874")
        #expect(result["elements"] == #"[{"enabled":true,"h":0.4,"label":"a/b","role":"Button","w":0.3,"x":0.1,"y":0.2}]"#)
        let decoded = try JSONDecoder().decode([UIElementSnapshot].self, from: Data(try #require(result["elements"]).utf8))
        #expect(decoded == tree.elements)
    }

    @Test func identifierIsInTheJSONOnlyWhenSet() throws {
        let tree = UITreeSnapshot(width: 1, height: 1, elements: [
            UIElementSnapshot(role: "Button", label: nil, value: nil, identifier: "ok", x: 0, y: 0, w: 1, h: 1, enabled: true),
        ])
        #expect(tree.result["elements"] == #"[{"enabled":true,"h":1,"identifier":"ok","role":"Button","w":1,"x":0,"y":0}]"#)
    }

    @Test func emptyTreeIsAnEmptyArray() {
        #expect(UITreeSnapshot(width: 1, height: 1, elements: []).result["elements"] == "[]")
    }

    @Test func errorTexts() {
        #expect(UITreeError.noFrontmostApp.description == "no frontmost app")
        #expect(UITreeError.timedOut.description == "accessibility timed out")
        #expect(UITreeError.unavailable("device not booted").description == "accessibility unavailable: device not booted")
    }
}

final class FakeAccessibility: AccessibilityProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [DeviceOrientation] = []
    private var follows: [Bool] = []
    let available: Bool
    let outcome: Result<UITreeSnapshot, UITreeError>

    init(available: Bool = true, outcome: Result<UITreeSnapshot, UITreeError> = .success(UITreeSnapshot(width: 1, height: 2, elements: []))) {
        self.available = available
        self.outcome = outcome
    }

    var orientations: [DeviceOrientation] { lock.withLock { seen } }
    var contentFollows: [Bool] { lock.withLock { follows } }

    func isAccessibilityAvailable(_ frameworks: LoadedFrameworks?) -> Bool { available }

    func frontmostTree(udid: String, developerDir: String, orientation: DeviceOrientation, contentFollows: Bool)
        async throws(UITreeError) -> UITreeSnapshot {
        lock.withLock { seen.append(orientation); follows.append(contentFollows) }
        return try outcome.get()
    }
}

/// Blocks until its task is cancelled, like the live reader: the cancel handler sets the stop flag the walk polls.
final class CancelAwareAccessibility: AccessibilityProvider, @unchecked Sendable {
    let stop = StopFlag()
    private let lock = NSLock()
    private var running = 0
    private var started = false

    var runningCount: Int { lock.withLock { running } }
    var hasStarted: Bool { lock.withLock { started } }

    func isAccessibilityAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }

    func frontmostTree(udid: String, developerDir: String, orientation: DeviceOrientation, contentFollows: Bool)
        async throws(UITreeError) -> UITreeSnapshot {
        lock.withLock { running += 1; started = true }
        defer { lock.withLock { running -= 1 } }
        await withTaskCancellationHandler {
            while !stop.cancelled { do { try await Task.sleep(for: .milliseconds(2)) } catch { break } }
        } onCancel: {
            stop.cancel()
        }
        throw .cancelled
    }
}

@Suite(.timeLimit(.minutes(1))) struct UITreeOpCancellationTests {
    @Test func cancelledWalkRepliesCancelledAndLeavesNothingRunning() async {
        let provider = CancelAwareAccessibility()
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAccessibility(provider)
        let task = Task { await ops.handle(WorkerRequest(id: 9, op: "uiTree", udid: "29538E17-8269-4C7D-8A36-EB05753DA1A2")) }
        #expect(await waitFor { provider.hasStarted })
        task.cancel()
        let reply = await task.value
        #expect(reply == .failure(9, "cancelled"))
        #expect(provider.stop.cancelled)
        #expect(provider.runningCount == 0)
    }
}

@Suite(.timeLimit(.minutes(1))) struct UITreeOpTests {
    private let udid = "29538E17-8269-4C7D-8A36-EB05753DA1A2"

    @Test func replyCarriesTheTree() async {
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAccessibility(FakeAccessibility())
        let reply = await ops.handle(WorkerRequest(id: 3, op: "uiTree", udid: udid))
        #expect(reply == .success(3, ["width": "1", "height": "2", "elements": "[]"]))
    }

    @Test func unavailableProbeRefusesAndExplainsInHello() async {
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAccessibility(FakeAccessibility(available: false))
        #expect(await ops.handle(WorkerRequest(id: 1, op: "uiTree", udid: udid)) == .failure(1, "accessibility unavailable"))
        let hello = await ops.handle(WorkerRequest(id: 2, op: "hello"))
        #expect(hello.result?["capabilities"] == "")
        #expect(hello.result?["reason.accessibility"] == WorkerOpTable.accessibilityUnavailableReason)
    }

    @Test func helloAdvertisesAccessibility() async {
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAccessibility(FakeAccessibility())
        let hello = await ops.handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.result?["capabilities"] == "accessibility")
        #expect(hello.result?["reason.accessibility"] == nil)
    }

    @Test(arguments: [UITreeError.noFrontmostApp, .timedOut, .unavailable("device not booted")])
    func errorsBecomeMessages(error: UITreeError) async {
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }).withAccessibility(FakeAccessibility(outcome: .failure(error)))
        #expect(await ops.handle(WorkerRequest(id: 1, op: "uiTree", udid: udid)) == .failure(1, error.description))
    }

    /// The tree is mapped with the orientation the HID ops track (one cell per table).
    @Test func usesTheTrackedOrientation() async {
        let accessibility = FakeAccessibility()
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(FakeHIDProvider()).withAccessibility(accessibility)
        _ = await ops.handle(WorkerRequest(id: 1, op: "uiTree", udid: udid))
        let set = await ops.handle(WorkerRequest(id: 2, op: "orientationSet", udid: udid, args: ["value": "landscapeRight"]))
        #expect(set.ok)
        _ = await ops.handle(WorkerRequest(id: 3, op: "uiTree", udid: udid))
        #expect(accessibility.orientations == [.portrait, .landscapeRight])
        #expect(accessibility.contentFollows == [false, false])
    }

    /// #1255: a foldable's lit inner screen whose own orientation was read: that is the content's orientation, so the
    /// tree is built as already displayed.
    @Test func innerScreenOwnOrientationIsFollowedContent() async {
        let fold = FoldState()
        fold.update {
            $0.screens = [FoldScreen(id: 1, width: 1398, height: 2034, isMain: true), FoldScreen(id: 3, width: 2007, height: 2853, isMain: false)]
            $0.lit = $0.screens[1]
            $0.orientation = .landscapeRight
        }
        let accessibility = FakeAccessibility()
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }, fold: fold).withAccessibility(accessibility)
        _ = await ops.handle(WorkerRequest(id: 1, op: "uiTree", udid: udid))
        #expect(accessibility.orientations == [.landscapeRight])
        #expect(accessibility.contentFollows == [true])
    }

    /// The closed cover turned by the guest pose (its own orientation stays portrait): whether the app turned with it is
    /// the tree's to tell (a portrait-only app stays portrait), so content is not assumed to follow.
    @Test(arguments: [true, false])
    func coverPoseIsNotFollowedContent(innerPoseFallback: Bool) async {
        let fold = FoldState()
        fold.update {
            $0.screens = [FoldScreen(id: 1, width: 1398, height: 2034, isMain: true), FoldScreen(id: 3, width: 2007, height: 2853, isMain: false)]
            if innerPoseFallback {
                $0.lit = $0.screens[1]
                $0.innerPose = .landscapeLeft
            } else {
                $0.lit = $0.screens[0]
                $0.orientation = .portrait
                $0.coverPose = .landscapeLeft
            }
        }
        let accessibility = FakeAccessibility()
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }, fold: fold).withAccessibility(accessibility)
        _ = await ops.handle(WorkerRequest(id: 1, op: "uiTree", udid: udid))
        #expect(accessibility.orientations == [.landscapeLeft])
        #expect(accessibility.contentFollows == [false])
    }
}
