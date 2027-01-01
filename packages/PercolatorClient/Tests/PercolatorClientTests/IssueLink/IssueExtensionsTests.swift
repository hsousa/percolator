#if os(macOS)
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// Settings' switches for the issue extension (#1709): files written only for a browser that is on, and a socket only while one is.
@MainActor @Suite(.timeLimit(.minutes(1))) struct IssueExtensionsTests {
    static let all = BrowserFolder.grouping(ChromiumBrowser.all)
    static let helium = all.first { $0.browsers[0].id == "helium" }!
    static let chrome = all.first { $0.browsers[0].id == "chrome" }!

    @MainActor final class Rig {
        /// Short: a socket's path has a limit.
        let root = URL(filePath: "/tmp/pie-\(UUID().uuidString.prefix(8))")
        let harness = HostsStoreTests.Harness()
        let hosts: HostsStore
        let defaults = UserDefaults(suiteName: "issue-extensions-\(UUID().uuidString)")!
        var installed: Set<String> = ["helium", "brave"]
        private(set) var registration: BrowserRegistration

        init() {
            hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
            registration = BrowserRegistration(support: root.appending(path: "support"), helper: URL(filePath: "/Applications/P.app/h"), flavor: .debug)
        }

        /// The app, as launched from `app`.
        func launch(app: String = "P", socket: URL? = nil, safari: IssueExtensions.Safari? = nil) -> IssueExtensions {
            registration = BrowserRegistration(
                support: root.appending(path: "support"), helper: URL(filePath: "/Applications/\(app).app/h"), flavor: .debug)
            return IssueExtensions(
                service: IssueLinkService(hosts: hosts, scheme: "percolator-dev", shippedVersion: "new", defaults: defaults),
                registration: registration, extensionFolder: nil, socket: socket ?? root.appending(path: "l.sock"),
                safari: safari ?? .init(place: nil, isOn: { nil }, openSettings: { nil }), defaults: defaults,
                isInstalled: { self.installed.contains($0.id) })
        }

        func finish() {
            harness.cleanUp()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func nothingIsWrittenOrOpenedUntilABrowserIsOn() {
        let rig = Rig()
        defer { rig.finish() }
        let extensions = rig.launch()
        extensions.start()
        #expect(extensions.folders.map(\.name) == ["Helium", "Brave"], "only installed ones, by their own name")
        #expect(!extensions.service.isListening && !FileManager.default.fileExists(atPath: rig.root.path))
        extensions.set(Self.helium, on: true)
        #expect(extensions.service.isListening && extensions.service.allowed == ["helium"])
        #expect(rig.registration.isOn(Self.helium) && !rig.registration.isOn(Self.chrome))
        extensions.set(Self.helium, on: false)
        #expect(!extensions.service.isListening && extensions.service.allowed.isEmpty && !rig.registration.isOn(Self.helium))
    }

    /// Safari (#1710): its socket needs no switch of ours, and Settings says what Safari says.
    @Test func safarisSocketIsOpenWhileTheAppRunsAndItsStateIsSafaris() async {
        let rig = Rig()
        defer { rig.finish() }
        let place = SafariIssueLink.Place(socket: rig.root.appending(path: "s.sock"), program: URL(filePath: "/bin/ls"))
        var answers: [Bool?] = [true, false, nil]
        let extensions = rig.launch(safari: .init(place: place, isOn: { answers.removeFirst() }, openSettings: { "no Safari" }))
        #expect(!extensions.service.isListeningToSafari && extensions.safariStatus == .unknown)
        extensions.start()
        #expect(extensions.service.isListeningToSafari && !extensions.service.isListening && extensions.safariError == nil)
        extensions.set(Self.helium, on: true)
        extensions.set(Self.helium, on: false)
        #expect(FileManager.default.fileExists(atPath: place.socket.path), "the other browsers' switches leave it open")
        for status in [IssueExtensions.SafariStatus.on, .off, .unknown] {
            await extensions.refreshSafari()
            #expect(extensions.safariStatus == status)
        }
        await extensions.openSafariSettings()
        #expect(extensions.safariError == "no Safari")
    }

    /// Only the extension in the app may ask: another program of the person's is closed unanswered.
    @Test func safarisSocketAnswersNoOtherProgram() async throws {
        let rig = Rig()
        defer { rig.finish() }
        let place = SafariIssueLink.Place(socket: rig.root.appending(path: "s.sock"), program: URL(filePath: "/bin/ls"))
        let extensions = rig.launch(safari: .init(place: place, isOn: { nil }, openSettings: { nil }))
        extensions.start()
        #expect(extensions.service.isListeningToSafari)
        let link = SafariIssueLink(scheme: "percolator-dev", dial: { try await SocketTransport.connect(unixPath: place.socket.path) })
        // Closed while it still connects, it reads as no app running; either way nothing of the app's is told.
        let answer = await link.answer(SafariIssueLinkTests.question())
        #expect(answer.refused == true || answer.answers.map(\.state?.closed) == [true])
    }

    @Test func aBrowserStaysOnAcrossLaunchesAndFollowsTheApp() throws {
        let rig = Rig()
        defer { rig.finish() }
        let first = rig.launch()
        first.start()
        first.set(Self.helium, on: true)
        first.service.stop()
        let second = rig.launch(app: "Moved")
        second.start()
        defer { second.service.stop() }
        #expect(second.on == [Self.helium.id] && second.service.isListening)
        #expect(try String(contentsOf: rig.registration.file(in: Self.helium), encoding: .utf8).contains("/Applications/Moved.app/h"))
    }

    /// An uninstalled browser that is on can still be turned off, and its folder is not made again.
    @Test func aBrowserThatIsGoneStaysListedWhileOn() throws {
        let rig = Rig()
        defer { rig.finish() }
        let first = rig.launch()
        first.start()
        first.set(Self.helium, on: true)
        first.service.stop()
        rig.installed = []
        try FileManager.default.removeItem(at: rig.root.appending(path: "support"))
        let second = rig.launch()
        second.start()
        #expect(second.folders == [Self.helium] && !rig.registration.isOn(Self.helium))
        second.set(Self.helium, on: false)
        second.refresh()
        #expect(second.folders.isEmpty && second.errorMessage == nil)
    }

    @Test func aFailureIsSaidAndLeavesTheSwitchOff() throws {
        let rig = Rig()
        defer { rig.finish() }
        // A file where the browsers' folders go.
        try FileManager.default.createDirectory(at: rig.root, withIntermediateDirectories: true)
        try Data().write(to: rig.root.appending(path: "support"))
        let extensions = rig.launch()
        extensions.start()
        extensions.set(Self.helium, on: true)
        #expect(extensions.on.isEmpty && extensions.errorMessage != nil && !extensions.service.isListening)
    }

    @Test func aSocketThatCantOpenIsSaid() {
        let rig = Rig()
        defer { rig.finish() }
        let extensions = rig.launch(socket: URL(filePath: "/tmp/" + String(repeating: "x", count: 200)))
        extensions.start()
        extensions.set(Self.helium, on: true)
        #expect(extensions.errorMessage != nil && !extensions.service.isListening)
    }

    @Test func theStatusIsTheExtensionsLastWord() async throws {
        let rig = Rig()
        defer { rig.finish() }
        let extensions = rig.launch()
        extensions.start()
        extensions.set(Self.helium, on: true)
        extensions.set(Self.chrome, on: true)
        defer { extensions.service.stop() }
        #expect(extensions.status(of: Self.helium) == .notLoaded)

        func connect(_ browser: String, _ version: String) async throws -> (LoopbackTransport, Task<Void, Never>) {
            let (app, helper) = LoopbackTransport.pair()
            let serving = Task { await extensions.service.serve(app) }
            try await helper.send(Frame(kind: .control, payload: IssueLinkRequest.hello(version: version, browser: browser).data))
            #expect(await waitFor { extensions.service.connected.contains(browser) })
            return (helper, serving)
        }
        let (old, oldServing) = try await connect("brave", "old")
        #expect(extensions.status(of: Self.chrome) == .outdated, "Brave reads Chrome's folder")
        old.cancel()
        await oldServing.value
        #expect(extensions.status(of: Self.chrome) == .outdated, "still the one it has")

        let (new, serving) = try await connect("helium", "new")
        #expect(extensions.status(of: Self.helium) == .connected)
        // Turned off: the extension that is connected is cut off, and refused when it comes back.
        extensions.set(Self.helium, on: false)
        await serving.value
        #expect(extensions.service.connected.isEmpty)
        var said: [Bool?] = []
        for try await frame in new.frames { said.append(try JSONDecoder().decode(IssueLinkReply.self, from: frame.payload).welcome) }
        #expect(said == [true, false], "told, so the helper doesn't wait for the app")
        let at = try #require(extensions.service.seen["helium"]?.at)
        #expect(extensions.status(of: Self.helium) == .seen(at))
        new.cancel()
        let (app, refused) = LoopbackTransport.pair()
        let refusing = Task { await extensions.service.serve(app) }
        try await refused.send(Frame(kind: .control, payload: IssueLinkRequest.hello(version: "new", browser: "helium").data))
        await refusing.value
        var frames = 0
        for try await _ in refused.frames { frames += 1 }
        #expect(frames == 0, "no welcome: the helper ends instead of trying again")
    }
}
#endif
