import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Parks every simctl call whose first argument is `verb` until its task is cancelled; `waitParked` returns once one is.
private final class ParkingVerbSimctl: SimctlRunning, Sendable {
    let routes = RoutingSimctl()
    private let verb: String
    private let parked: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    init(parking verb: String) {
        self.verb = verb
        (parked, signal) = AsyncStream.makeStream(of: Void.self)
    }
    func waitParked() async { for await _ in parked { return } }
    func run(_ arguments: [String]) async throws -> Data {
        guard arguments.first == verb else { return try await routes.run(arguments) }
        signal.yield()
        try await Task.sleep(for: .seconds(3600))
        return Data()
    }
}

/// `SimulatorService.uiTree|text|app` (#291) over `StubWorker` and a routed simctl.
@Suite(.timeLimit(.minutes(1))) struct SimulatorAgentOpsTests {
    static let udid = SimulatorActionTests.udid
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private var device: SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: Self.udid) }
    private static let list = ["list", "devices", "-j"]

    private func make(_ worker: StubWorker = StubWorker(), simctl: any SimctlRunning = FakeSimctl(responses: [])) -> SimulatorService {
        SimulatorService(simctl: simctl, workerFactory: { _ in worker }, attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
    }

    private func failure(_ body: () async throws -> Void) async -> ProtocolError? {
        do { try await body(); return nil } catch let error as ProtocolError { return error } catch {
            return ProtocolError(code: .internalError, message: "\(error)")
        }
    }

    private func text(_ text: String, keys: [String]? = nil) -> SimulatorTextParams {
        SimulatorTextParams(sessionID: session, udid: Self.udid, text: text, keys: keys)
    }

    private func app(_ action: SimulatorAppAction, _ value: String, udid: String = Self.udid) -> SimulatorAppParams {
        SimulatorAppParams(sessionID: session, udid: udid, action: action, value: value)
    }

    private static let treeResult = [
        "width": "402", "height": "874",
        "elements": #"[{"enabled":true,"h":0.05,"label":"General","role":"Button","w":0.9,"x":0.05,"y":0.2},{"enabled":false,"h":0.1,"role":"StaticText","value":"42","w":0.5,"x":0,"y":0}]"#,
    ]

    // MARK: uiTree

    @Test func uiTreeMapsTheWorkersReply() async throws {
        let worker = StubWorker(capabilities: ["accessibility"])
        await worker.setReply("uiTree", result: Self.treeResult)
        let service = make(worker)
        let holder = UUID()
        _ = try await service.attach(device, holder: holder, wantsRing: false)
        let tree = try await service.uiTree(device, connection: holder)
        #expect(tree == SimulatorUITree(width: 402, height: 874, elements: [
            SimulatorUIElement(role: "Button", label: "General", x: 0.05, y: 0.2, w: 0.9, h: 0.05, enabled: true),
            SimulatorUIElement(role: "StaticText", value: "42", x: 0, y: 0, w: 0.5, h: 0.1, enabled: false),
        ]))
        #expect(await worker.requests.last.map { [$0.op: $0.args] } == ["uiTree": [:]])
    }

    @Test func anUnreadableTreeIsUnavailable() async throws {
        for result: [String: String]? in [nil, ["height": "1", "elements": "[]"], ["width": "x", "height": "1", "elements": "[]"],
                                          ["width": "1", "height": "1", "elements": "{"], ["width": "-1", "height": "1", "elements": "[]"],
                                          ["width": "1", "height": "1"]] {
            let worker = StubWorker(capabilities: ["accessibility"])
            await worker.setReply("uiTree", result: result)
            let service = make(worker)
            _ = try await service.attach(device, holder: UUID(), wantsRing: false)
            let error = await failure { _ = try await service.uiTree(device, connection: nil) }
            #expect(error?.code == .simulatorUnavailable, "\(String(describing: result))")
            #expect(error?.message == "The simulator returned an unreadable UI tree")
        }
    }

    @Test func anInvalidTreeIsRefusedWholeNotClamped() throws {
        func element(x: String = "0.1", y: String = "0.1", w: String = "0.5", h: String = "0.5") -> String {
            #"{"enabled":true,"h":\#(h),"role":"Button","w":\#(w),"x":\#(x),"y":\#(y)}"#
        }
        func result(_ elements: String, width: String = "402", height: String = "874") -> [String: String] {
            ["width": width, "height": height, "elements": "[\(elements)]"]
        }
        let invalid = [
            result(element(x: "-0.1")), result(element(y: "1.5")), result(element(w: "2")), result(element(h: "-1")),
            result(element(x: "1e999")),
            result(element() + "," + element(w: "1.0001")),
            result(element(), width: "0"), result(element(), height: "0"),
            result(Array(repeating: element(), count: SimulatorService.maxUITreeElements + 1).joined(separator: ",")),
        ]
        for reply in invalid {
            do {
                _ = try SimulatorService.uiTree(from: reply)
                Issue.record("accepted \(reply["elements"]?.prefix(80) ?? "")")
            } catch let error as ProtocolError {
                #expect(error.code == .simulatorUnavailable)
            }
        }
        let edge = result(element(x: "0", y: "0", w: "1", h: "1"))
        #expect(try SimulatorService.uiTree(from: edge).elements.count == 1)
        let full = result(Array(repeating: element(), count: SimulatorService.maxUITreeElements).joined(separator: ","))
        #expect(try SimulatorService.uiTree(from: full).elements.count == SimulatorService.maxUITreeElements)
        #expect(try SimulatorService.uiTree(from: Self.treeResult).elements.count == 2)
    }

    @Test func uiTreeAndTextNeedTheDeviceAttachedAndHeldByTheCaller() async throws {
        let worker = StubWorker(capabilities: ["accessibility", "keyboard"])
        await worker.setReply("uiTree", result: Self.treeResult)
        let service = make(worker)
        let notAttached = ProtocolError(code: .simulatorNotAttached, message: "Attach the simulator first")
        #expect(await failure { _ = try await service.uiTree(device, connection: nil) } == notAttached)
        #expect(await failure { try await service.text(text("hi"), connection: nil) } == notAttached)
        let holder = UUID(), stranger = UUID()
        _ = try await service.attach(device, holder: holder, wantsRing: false)
        let before = await worker.requests.count
        #expect(await failure { _ = try await service.uiTree(device, connection: stranger) }?.code == .simulatorNotAttached)
        #expect(await failure { try await service.text(text("hi"), connection: stranger) }?.code == .simulatorNotAttached)
        #expect(await worker.requests.count == before)
        _ = try await service.uiTree(device, connection: holder)
        try await service.text(text("hi"), connection: holder)
        #expect(await worker.requests.suffix(2).map(\.op) == ["uiTree", "text"])
        // The holder released its hold: nothing attached any more.
        try await service.release(device, holder: holder)
        #expect(await failure { _ = try await service.uiTree(device, connection: holder) } == notAttached)
    }

    @Test func aMissingCapabilityIsUnavailableWithTheHellosReason() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        await worker.setReasons(["accessibility": "no developer directory"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let tree = await failure { _ = try await service.uiTree(device, connection: nil) }
        #expect(tree?.code == .simulatorUnavailable)
        #expect(tree?.message == "The simulator's accessibility tree isn't available: no developer directory")
        let typed = await failure { try await service.text(text("hi"), connection: nil) }
        #expect(typed?.code == .simulatorUnavailable)
        #expect(typed?.message == "Typing into the simulator isn't available")
        #expect(await worker.requests.contains { $0.op == "uiTree" || $0.op == "text" } == false)
    }

    @Test func aWorkerRefusalSurfacesItsMessageAndThrownErrorsPassThrough() async throws {
        let worker = StubWorker(capabilities: ["accessibility", "keyboard"])
        await worker.setReply("uiTree", ok: false, message: "no frontmost app")
        await worker.setReply("text", ok: false, message: "hid timed out")
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let refused = await failure { _ = try await service.uiTree(device, connection: nil) }
        #expect(refused?.code == .simulatorUnavailable)
        #expect(refused?.message == "no frontmost app")
        #expect(await failure { try await service.text(text("hi"), connection: nil) }?.message == "hid timed out")
        await worker.setThrowing("uiTree", error: ProtocolError(code: .workerFuse, message: "stopped after repeated crashes"))
        await worker.setThrowing("text", error: ProtocolError(code: .simulatorUnavailable, message: "The simulator worker crashed"))
        #expect(await failure { _ = try await service.uiTree(device, connection: nil) }?.code == .workerFuse)
        #expect(await failure { try await service.text(text("hi"), connection: nil) }?.message == "The simulator worker crashed")
    }

    @Test func aCancelledUITreeStopsWaiting() async throws {
        let worker = StubWorker(capabilities: ["accessibility"], hangOps: ["uiTree"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let device = device
        let task = Task { try await service.uiTree(device, connection: nil) }
        while await !worker.requests.contains(where: { $0.op == "uiTree" }) { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await worker.cancelledOps == ["uiTree"])
    }

    // MARK: text

    @Test func textSendsTheTextThenTheKeys() async throws {
        let worker = StubWorker(capabilities: ["keyboard"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.text(text("Hi 1!\n\t~", keys: ["return", "delete"]), connection: nil)
        try await service.text(text("", keys: ["escape"]), connection: nil)
        try await service.text(text("abc"), connection: nil)
        try await service.text(text("x", keys: []), connection: nil)
        let sent = await worker.requests.filter { $0.op == "text" }.map(\.args)
        #expect(sent == [["text": "Hi 1!\n\t~", "keys": "return,delete"], ["text": "", "keys": "escape"], ["text": "abc"], ["text": "x"]])
    }

    @Test func invalidTextOrKeysAreRefusedBeforeTheWorker() async throws {
        let worker = StubWorker(capabilities: ["keyboard"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let maxText = String(repeating: "a", count: SimulatorService.maxTextCharacters)
        try await service.text(text(maxText, keys: Array(repeating: "left", count: SimulatorService.maxTextKeys)), connection: nil)
        let before = await worker.requests.count
        let invalidText: [SimulatorTextParams] = [
            text(""), text("", keys: []), text(maxText + "a"), text("café"), text("👍"), text("a\u{07}"), text("\u{7F}"), text("e\u{301}"),
        ]
        for params in invalidText {
            let error = await failure { try await service.text(params, connection: nil) }
            #expect(error?.code == .invalidRequest, "\(params.text)")
            #expect(error?.message == "Invalid text", "\(params.text)")
        }
        let invalidKeys: [[String]] = [
            ["enter"], [""], ["Return"], [" return"], ["return,delete"], Array(repeating: "up", count: SimulatorService.maxTextKeys + 1),
        ]
        for keys in invalidKeys {
            let error = await failure { try await service.text(text("a", keys: keys), connection: nil) }
            #expect(error?.code == .invalidRequest, "\(keys)")
            #expect(error?.message == "Invalid key", "\(keys)")
        }
        #expect(await worker.requests.count == before)
    }

    // MARK: app

    @Test func appRunsSimctlWithTheExactArgv() async throws {
        let simctl = RoutingSimctl()
        simctl.on(Self.list, String(decoding: SimulatorActionTests.listing(state: "Booted"), as: UTF8.self))
        let cases: [(SimulatorAppParams, [String])] = [
            (app(.launch, "com.apple.Preferences"), ["launch", Self.udid, "com.apple.Preferences"]),
            (app(.terminate, "com.example.my-app"), ["terminate", Self.udid, "com.example.my-app"]),
            (app(.openURL, "https://example.com/a?b=c#d"), ["openurl", Self.udid, "https://example.com/a?b=c#d"]),
            (app(.openURL, "prefs:root=General"), ["openurl", Self.udid, "prefs:root=General"]),
        ]
        for (_, argv) in cases { simctl.on(argv, "") }
        let service = make(simctl: simctl)
        for (params, _) in cases { try await service.app(params) }
        #expect(simctl.calls.filter { $0 != Self.list } == cases.map(\.1))
    }

    @Test func invalidAppValuesAreRefusedBeforeSimctl() async throws {
        let simctl = RoutingSimctl()
        let service = make(simctl: simctl)
        let bundleIDs = ["", "-foo", "--help", "-", "com.x y", "com/x", "com.x;rm", "com.é", String(repeating: "a", count: 256), "a\u{0}b"]
        for value in bundleIDs {
            for action in [SimulatorAppAction.launch, .terminate] {
                let error = await failure { try await service.app(app(action, value)) }
                #expect(error?.code == .invalidRequest, "\(action) \(value)")
                #expect(error?.message == "Invalid bundle id", "\(value)")
            }
        }
        let urls = [
            "", "-x:y", "--url=http://x", "noscheme", "http:", ":foo", "1http://x", "ht tp://x", "http://a b", "http://a\tb",
            "http://a\nb", "http://a\u{07}", "http://a\u{0}", "h_t://x", "é://x",
            "http://" + String(repeating: "a", count: SimulatorService.maxURLLength - 6),
        ]
        for value in urls {
            let error = await failure { try await service.app(app(.openURL, value)) }
            #expect(error?.code == .invalidRequest, "\(value)")
            #expect(error?.message == "Invalid URL", "\(value)")
        }
        #expect(await failure { try await service.app(app(.launch, "com.x", udid: "-x")) }?.code == .invalidRequest)
        #expect(simctl.calls.isEmpty)
    }

    @Test func boundaryAppValuesAreAccepted() {
        #expect(SimulatorService.isBundleID(String(repeating: "a", count: 255)))
        #expect(SimulatorService.isBundleID("a"))
        #expect(SimulatorService.isBundleID("com.apple.mobilesafari"))
        #expect(SimulatorService.isOpenableURL("http://" + String(repeating: "a", count: SimulatorService.maxURLLength - 7)))
        #expect(SimulatorService.isOpenableURL("myapp+x.y-z://deep/link"))
        #expect(SimulatorService.isOpenableURL("mailto:a@b.c"))
    }

    @Test func appNeedsAListedBootedDevice() async throws {
        let shutdown = RoutingSimctl()
        shutdown.on(Self.list, String(decoding: SimulatorActionTests.listing(state: "Shutdown"), as: UTF8.self))
        let error = await failure { try await make(simctl: shutdown).app(app(.launch, "com.apple.Preferences")) }
        #expect(error?.code == .invalidRequest)
        #expect(error?.message == "Boot the simulator first")
        #expect(shutdown.calls == [Self.list])

        let other = RoutingSimctl()
        other.on(Self.list, String(decoding: SimulatorActionTests.listing(state: "Booted"), as: UTF8.self))
        let missing = await failure { try await make(simctl: other).app(app(.launch, "com.x", udid: "6F1D2B3A-0000-4000-8000-0000000000FF")) }
        #expect(missing?.code == .notFound)
        #expect(other.calls == [Self.list])
    }

    @Test func aFailingSimctlIsUnavailableWithItsMessage() async throws {
        let simctl = RoutingSimctl()
        simctl.on(Self.list, String(decoding: SimulatorActionTests.listing(state: "Booted"), as: UTF8.self))
        simctl.fail(["launch", Self.udid, "com.example.missing"])
        let error = await failure { try await make(simctl: simctl).app(app(.launch, "com.example.missing")) }
        #expect(error?.code == .simulatorUnavailable)
        #expect(error?.message == "nope")
    }

    @Test func aCancelledAppCallThrowsCancellation() async throws {
        let simctl = ParkingVerbSimctl(parking: "launch")
        simctl.routes.on(Self.list, String(decoding: SimulatorActionTests.listing(state: "Booted"), as: UTF8.self))
        let service = make(simctl: simctl)
        let params = app(.launch, "com.apple.Preferences")
        let task = Task { try await service.app(params) }
        await simctl.waitParked()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
