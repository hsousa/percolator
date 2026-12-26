import Foundation
import ImageIO
@testable import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// The demo world (#1182): the checked-in file, its checks, and everything the harness makes from it.
@Suite(.timeLimit(.minutes(1))) struct DemoWorldTests {
    static func world() throws -> DemoWorld { try DemoWorld.load() }

    // MARK: The checked-in world

    @Test func theCheckedInWorldLoadsWithNoProblem() throws {
        let world = try Self.world()
        #expect(world.groups.map(\.name) == ["Definitely Shipping in 2027", "Side Quests"])
        #expect(world.projects.map(\.name) == ["Goose Alarm", "Pigeon Post API", "Plant Therapist", "Sock Ledger", "dotfiles"])
        #expect(world.hosts.local == "This MacBook Pro")
        #expect(world.hosts.remotes == ["Studio Mac", "mini-under-the-desk"])
        #expect(world.session(named: "Shame the Snooze Button")?.parent == "Raise the Honk Limit to 11")
        #expect(world.session(named: "Shame the Snooze Button")?.turn?.approval?.command == "git push origin shame-the-snooze-button")
        #expect(world.session(named: "Lost Pigeon Delivery Limits")?.turn?.question?.question
            == "When a pigeon gets lost, should the delivery be refunded or retried with a new pigeon?")
        #expect(world.session(named: "Persist Fern Feelings")?.turn?.reply == "The fern's feelings are now persisted.")
        #expect(world.sessions.filter { $0.unread == true }.map(\.name) == [
            "Wing-Flap Watch Haptics", "OpenAPI Spec for Routes", "Persist Fern Feelings", "Speed Up Zsh Startup",
        ])
        #expect(world.slotJobs.map(\.label) == ["Goose Alarm test", "Pigeon Post build", "Sock Ledger test"])
        #expect(world.slotJobs.map(\.state) == [.running, .queued, .queued])
    }

    /// #1207: session names read as titles (Title Case, the way the namer titles a task), never kebab-case; the worktree branch is the kebab slug.
    @Test func sessionNamesAreTitleCaseAndBranchesKebab() throws {
        let world = try Self.world()
        for session in world.sessions {
            #expect(session.name.first?.isUppercase == true && session.name.contains(" ") && !session.name.contains("--"), "\(session.name)")
            #expect(session.branch == session.branch.lowercased() && !session.branch.contains(" "), "\(session.name)")
        }
        #expect(world.session(named: "Raise the Honk Limit to 11")?.branch == "raise-the-honk-limit-to-11")
    }

    /// The Raise the Honk Limit to 11 turn's Read shows the base file and its Edit applies to it: what the scene leaves in the diff.
    @Test func theToolRunReadsAndEditsTheFilesTheRepoHolds() throws {
        let world = try Self.world()
        let project = try #require(world.project(named: "Goose Alarm"))
        let turn = try #require(world.session(named: "Raise the Honk Limit to 11")?.turn)
        let base = DemoFiles.repo(project, world: world)
        let engine = try #require(base["Sources/HonkEngine.swift"].map { String(decoding: $0, as: UTF8.self) })
        let read = try #require(turn.steps?.first { $0.tool == "Read" })
        let numbered = engine.split(separator: "\n", omittingEmptySubsequences: false).dropLast().enumerated()
            .map { String(format: "%6d\t", $0.offset + 1) + $0.element }.joined(separator: "\n") + "\n"
        #expect(read.result == numbered)

        let edited = DemoFiles.applyingEdits(of: turn, to: base)
        let after = try #require(edited["Sources/HonkEngine.swift"].map { String(decoding: $0, as: UTF8.self) })
        #expect(after.contains("static let maxHonk = \(world.goose.maxHonk) // obviously"))
        #expect(edited.filter { base[$0.key] != $0.value }.keys.sorted() == ["Sources/HonkEngine.swift"])
    }

    @Test func anEditThatDoesNotMatchLeavesTheFile() throws {
        let turn = DemoWorld.Turn(
            prompt: "Edit", steps: [.init(tool: "Edit", input: .object([
                "file_path": .string("a.txt"), "old_string": .string("missing"), "new_string": .string("x"),
            ]), result: "")], reply: "Done.")
        let files = ["a.txt": Data("hello".utf8)]
        #expect(DemoFiles.applyingEdits(of: turn, to: files) == files)
        #expect(DemoFiles.applyingEdits(of: nil, to: files) == files)
    }

    // MARK: Checks

    static func broken(_ label: String) throws -> DemoWorld {
        var world = try Self.world()
        switch label {
        case "version": world.version = 2
        case "tint": world.groups[0].projects[0].tint = "orange"
        case "duplicate session": world.groups[1].projects[1].sessions[0].name = "Raise the Honk Limit to 11"
        case "duplicate branch slug": world.groups[1].projects[1].sessions[0].name = "raise the honk limit to 11!"
        case "duplicate project": world.groups[1].projects[1].name = "Goose Alarm"
        case "root not first": world.groups[0].projects[0].sessions.swapAt(0, 1)
        case "root a worktree": world.groups[0].projects[0].sessions[0].workspace = .worktree
        case "usage past full": world.providers?.claude?.usage?.sevenDay.utilization = 1.5
        case "usage never resets": world.providers?.claude?.usage?.fiveHour.resetsInMinutes = 0
        case "codex usage past full": world.providers?.codex?.usage?.fiveHour.utilization = -0.1
        case "a running model the catalog can't name": world.providers?.claude?.model = "claude-opus-9"
        case "a model without a name": world.providers?.codex?.models[0].displayName = ""
        case "a duplicate model":
            let first = try #require(world.providers?.claude?.models.first)
            world.providers?.claude?.models.append(first)
        case "an empty catalog": world.providers?.codex?.models = []
        case "slash in a name": world.groups[0].projects[0].sessions[1].name = "a/b"
        case "unknown parent": world.groups[0].projects[0].sessions[2].parent = "nobody"
        case "a child without a turn": world.groups[0].projects[0].sessions[2].turn = nil
        case "a quote in a prompt": world.groups[0].projects[0].sessions[1].turn?.prompt = "say \"hi\""
        case "a reply while waiting": world.groups[0].projects[0].sessions[2].turn?.reply = "Done."
        case "no reply": world.groups[0].projects[0].sessions[1].turn?.reply = nil
        case "two shapes":
            let question = world.session(named: "Lost Pigeon Delivery Limits")?.turn?.question
            world.groups[0].projects[0].sessions[2].turn?.question = question
        case "one option": world.groups[0].projects[1].sessions[1].turn?.question?.options.removeLast()
        case "a page without a webApp": world.groups[1].projects[0].kind = nil
        case "an unknown reference": world.terminal.session = "nowhere"
        case "a simulator off its project": world.simulator.session = "Lost Pigeon Delivery Limits"
        case "a browser off a webApp": world.browser.session = "Trim Shell Startup Time"
        case "a long slot label": world.slotJobs[0].label = String(repeating: "x", count: 65)
        case "an absolute diff image": world.diff.image = "/etc/goose.png"
        case "equal diff sizes": world.diff.bigSize = world.diff.smallSize
        case "honk past the max": world.goose.honkLevel = world.goose.maxHonk + 1
        case "no groups": world.groups = []
        case "a prompt inside another": world.groups[1].projects[0].sessions[0].turn?.prompt = "Add delivery limits"
        case "a page without answers": world.groups[1].projects[0].page?.answers = []
        case "a step without an input object": world.groups[0].projects[0].sessions[1].turn?.steps?[0].input = .string("x")
        default: Issue.record("unknown case \(label)")
        }
        return world
    }

    @Test(arguments: [
        "version", "tint", "duplicate session", "duplicate branch slug", "duplicate project", "root not first", "root a worktree", "usage past full", "usage never resets", "slash in a name",
        "codex usage past full", "a running model the catalog can't name", "a model without a name", "a duplicate model", "an empty catalog",
        "unknown parent", "a child without a turn", "a quote in a prompt", "a reply while waiting", "no reply", "two shapes",
        "one option", "a page without a webApp", "an unknown reference", "a simulator off its project", "a browser off a webApp",
        "a long slot label", "an absolute diff image", "equal diff sizes", "honk past the max", "no groups",
        "a page without answers", "a step without an input object", "a prompt inside another",
    ])
    func aBrokenWorldNamesItsProblem(_ label: String) throws {
        #expect(try Self.broken(label).problem != nil, "\(label)")
    }

    @Test func loadRefusesAWorldWithAProblem() throws {
        var world = try Self.world()
        world.version = 9
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "world.json")
        try JSONEncoder().encode(world).write(to: file)
        #expect(throws: FixtureError.self) { try DemoWorld.load(from: file) }
    }

    @Test func promptsKeepToTextJSONEncodesAsItself() {
        #expect(DemoWorld.promptProblem("Make it louder, it's quiet.") == nil)
        for bad in ["", "a/b", "a\\b", "a\"b", "a\nb", String(repeating: "x", count: 201)] {
            #expect(DemoWorld.promptProblem(bad) != nil, "\(bad)")
        }
    }

    // MARK: Turns

    static func objects(_ lines: [String]) throws -> [[String: Any]] {
        try lines.map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    }

    @Test func aToolRunTurnCallsEachToolThenReplies() throws {
        let turn = try #require(try Self.world().session(named: "Raise the Honk Limit to 11")?.turn)
        let objects = try Self.objects(DemoTurns.lines(for: turn, id: "t"))
        #expect(objects.first?["subtype"] as? String == "init")
        let tools = objects.compactMap { object -> String? in
            guard let message = object["message"] as? [String: Any], let content = message["content"] as? [[String: Any]] else { return nil }
            return content.first { $0["type"] as? String == "tool_use" }?["name"] as? String
        }
        #expect(tools == ["Read", "Edit", "Bash", "mcp__percolator__simulator_open"])
        #expect(objects.last?["type"] as? String == "result")
        #expect(objects.last?["result"] as? String == turn.reply)
        #expect(!objects.contains { $0["type"] as? String == "control_request" })
    }

    @Test func anApprovalTurnAsksForItsCommandBeforeItEnds() throws {
        let turn = try #require(try Self.world().session(named: "Shame the Snooze Button")?.turn)
        let objects = try Self.objects(DemoTurns.lines(for: turn, id: "t"))
        let ask = try #require(objects.firstIndex { $0["type"] as? String == "control_request" })
        let request = try #require(objects[ask]["request"] as? [String: Any])
        #expect(request["subtype"] as? String == "can_use_tool")
        #expect(request["tool_name"] as? String == "Bash")
        #expect((request["input"] as? [String: Any])?["command"] as? String == "git push origin shame-the-snooze-button")
        #expect(objects[(ask + 1)...].contains { $0["type"] as? String == "result" }, "the rest once answered")
        #expect(!objects[..<ask].contains { $0["type"] as? String == "result" })
    }

    @Test func aQuestionTurnAsksItsQuestionWithItsOptions() throws {
        let turn = try #require(try Self.world().session(named: "Lost Pigeon Delivery Limits")?.turn)
        let objects = try Self.objects(DemoTurns.lines(for: turn, id: "t"))
        let request = try #require(objects.first { $0["type"] as? String == "control_request" }?["request"] as? [String: Any])
        #expect(request["tool_name"] as? String == "AskUserQuestion")
        let questions = try #require((request["input"] as? [String: Any])?["questions"] as? [[String: Any]])
        #expect(questions.first?["question"] as? String == turn.question?.question)
        #expect((questions.first?["options"] as? [[String: Any]])?.compactMap { $0["label"] as? String }
            == ["Refund", "Retry with a new pigeon"])
    }

    @Test func turnsAreWrittenAsPromptAndReplayPairsForSessionsWithATurn() throws {
        let world = try Self.world()
        let temp = try TempDir()
        defer { temp.remove() }
        try DemoTurns.write(world, into: temp.url)
        let directory = temp.url.appending(path: DemoTurns.directoryName)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let withTurns = world.sessions.enumerated().filter { $0.element.turn != nil }.map(\.offset)
        #expect(names == withTurns.flatMap { ["\($0).jsonl", "\($0).prompt"] }.sorted())
        for index in withTurns {
            let prompt = try String(contentsOf: directory.appending(path: "\(index).prompt"), encoding: .utf8)
            #expect(prompt == world.sessions[index].turn?.prompt)
        }
    }

    // MARK: Files

    @Test func theGooseIsDrawnAtEachSize() throws {
        for size in [64, 192] {
            let data = DemoFiles.goosePNG(size: size)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == size && image.height == size)
        }
    }

    @Test func thePageAsksTheWorldsQuestionEscaped() throws {
        let page = DemoWorld.Page(title: "A <b>", question: "How & why?", answers: ["One", "Two \"2\""])
        let html = DemoFiles.html(page)
        #expect(html.contains("<title>A &lt;b&gt;</title>"))
        #expect(html.contains("<h1>How &amp; why?</h1>"))
        #expect(html.contains("<button>Two &quot;2&quot;</button>"))
    }

    @Test func theAppShowsTheGooseWorld() throws {
        let goose = try Self.world().goose
        let source = DemoFiles.app(goose)
        #expect(source.contains("static let alarm = \"\(goose.alarm)\""))
        #expect(source.contains("static let snooze = \"\(goose.snooze)\""))
        #expect(source.contains("static let awake = \"\(goose.awake)\""))
        #expect(source.contains("static let honkLevel = \(goose.honkLevel).0"))
        #expect(!source.contains("{{"))
        #expect(source.contains("HonkEngine.maxHonk"))
        #expect(DemoFiles.swiftLiteral("a \"b\" \\") == "a \\\"b\\\" \\\\")
    }

    @Test func theAppsInfoPlistNamesItsBundle() throws {
        let data = try DemoFiles.infoPlist(bundleID: "com.example.Goose", sdkVersion: "27.0")
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["CFBundleIdentifier"] as? String == "com.example.Goose")
        #expect(plist["CFBundleExecutable"] as? String == "GooseAlarm")
        #expect(plist["MinimumOSVersion"] as? String == "27.0")
    }

    @Test func projectsWithoutAKindHoldOnlyNotes() throws {
        let world = try Self.world()
        let files = DemoFiles.repo(try #require(world.project(named: "dotfiles")), world: world)
        #expect(files.keys.sorted() == ["README.md", "notes.txt"])
        let page = DemoFiles.repo(try #require(world.project(named: "Plant Therapist")), world: world)
        #expect(page.keys.sorted() == ["README.md", "index.html"])
    }

    // MARK: Helpers

    @Test func thePageServerAnswersGetsWithThePageAndNothingElse() {
        let page = Data("<p>fern</p>".utf8)
        let get = String(decoding: DemoPageServer.response(requestLine: "GET / HTTP/1.1", page: page), as: UTF8.self)
        #expect(get.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(get.hasSuffix("\r\n\r\n<p>fern</p>"))
        #expect(get.contains("Content-Length: 11\r\n"))
        let post = String(decoding: DemoPageServer.response(requestLine: "POST / HTTP/1.1", page: page), as: UTF8.self)
        #expect(post.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"))
        #expect(post.hasSuffix("Content-Length: 0\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"))
    }

    @Test func thePageServerServesThePageOnLoopback() async throws {
        let server = try await DemoPageServer.start(page: Data("<p>fern</p>".utf8))
        defer { server.stop() }
        #expect(server.url == "http://127.0.0.1:\(server.port)/")
        let (data, response) = try await URLSession.shared.data(from: try #require(URL(string: server.url)))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(data == Data("<p>fern</p>".utf8))
    }

    private func runtime(_ version: String, _ phones: [String], platform: String = "iOS", available: Bool = true) -> String {
        let types = phones.map { #"{"name":"\#($0)","identifier":"\#($0)"}"# }.joined(separator: ",")
        return #"{"platform":"\#(platform)","version":"\#(version)","identifier":"\#(version)","isAvailable":\#(available),"#
            + #""supportedDeviceTypes":[\#(types)]}"#
    }

    private func phone(_ runtimes: String...) -> DemoSimulator.Phone? {
        DemoSimulator.phone(inRuntimesJSON: Data(#"{"runtimes":[\#(runtimes.joined(separator: ","))]}"#.utf8))
    }

    @Test func theSimulatorIsTheNewestProIPhoneWhateverTheListsOrder() {
        let newest = DemoSimulator.Phone(type: "iPhone 18 Pro", runtime: "27.3")
        #expect(phone(runtime("27.3", ["iPhone 11 Pro", "iPhone 18 Pro", "iPhone 18 Pro Max", "iPad Air"])) == newest)
        // Xcode 27.3 lists the newest first.
        #expect(phone(runtime("27.3", ["iPhone 18 Pro", "iPhone 18 Pro Max", "iPhone 11 Pro", "iPhone 9 Pro"])) == newest)
        #expect(phone(runtime("27.3", ["iPhone Air", "iPhone 16e", "iPhone 17"]))?.type == "iPhone 17")
    }

    @Test func theSimulatorUsesTheNewestInstalledRuntimeThatRunsIt() {
        let pro = ["iPhone 18 Pro"]
        #expect(phone(runtime("27.3", pro), runtime("27.10", pro), runtime("27.0", pro))?.runtime == "27.10")
        #expect(phone(runtime("27.0", pro), runtime("27.1", ["iPhone Duo"]))?.runtime == "27.0")
        #expect(phone(runtime("27.0", pro), runtime("27.3", pro, available: false))?.runtime == "27.0")
        #expect(phone(runtime("27.0", pro, platform: "tvOS")) == nil)
        #expect(phone() == nil)
        #expect(DemoSimulator.phone(inRuntimesJSON: Data("{}".utf8)) == nil)
    }

    @Test func theAppTargetsTheSDKsMajorVersion() {
        #expect(DemoSimulator.deploymentTarget(sdkVersion: "27.2\n") == "27.0")
        #expect(DemoSimulator.deploymentTarget(sdkVersion: "28") == "28.0")
        #expect(DemoSimulator.deploymentTarget(sdkVersion: "") == "27.0")
    }

    @Test func aFailingToolThrowsWithItsOutput() async throws {
        await #expect(throws: FixtureError.self) { try await DemoSimulator.run(["/usr/bin/false"]) }
        #expect(try await DemoSimulator.run(["/bin/echo", "honk"]) == "honk\n")
    }

    @Test func theDemoCommandReadsItsFlags() throws {
        let command = try DemoCommand(arguments: ["--daemon", "/d", "--home-root", "/h", "--world", "/w.json", "--no-simulator"])
        #expect(command.daemon.path == "/d")
        #expect(command.homeRoot.path == "/h")
        #expect(command.world.path == "/w.json")
        #expect(command.options == DemoSceneOptions(simulator: false, browser: true))
        let defaults = try DemoCommand(arguments: ["--daemon", "/d", "--no-browser"])
        #expect(defaults.world == DemoWorld.file)
        #expect(defaults.homeRoot.path == "/tmp")
        #expect(defaults.options == DemoSceneOptions(simulator: true, browser: false))
        #expect(throws: HarnessCommand.UsageError.self) { try DemoCommand(arguments: []) }
        #expect(throws: HarnessCommand.UsageError.self) { try DemoCommand(arguments: ["--daemon"]) }
        #expect(throws: HarnessCommand.UsageError.self) { try DemoCommand(arguments: ["--daemon", "/d", "--loud"]) }
    }

    @Test func theDemoCommandRefusesADaemonThatIsNotExecutable() async throws {
        let command = try DemoCommand(arguments: ["--daemon", "/nonexistent/percolatord"])
        await #expect(throws: HarnessCommand.UsageError.self) { try await command.run {} }
    }

    @Test func theLaunchCommandPointsTheAppAtTheHome() {
        let info = DemoSceneInfo(id: "d", home: "/tmp/pci-d", hostID: "ui-d", sessions: [], slotJobIDs: [])
        #expect(info.launchCommand == "PERCOLATOR_HOME='/tmp/pci-d' <Percolator.app>/Contents/MacOS/Percolator -SkipDaemonRegistration")
    }

    @Test func optionsDefaultToEverythingOn() throws {
        #expect(try JSONDecoder().decode(DemoSceneOptions.self, from: Data("{}".utf8)) == DemoSceneOptions())
        #expect(try JSONDecoder().decode(DemoSceneOptions.self, from: Data(#"{"browser":false}"#.utf8))
            == DemoSceneOptions(simulator: true, browser: false))
    }

    @Test func theDemoConfigLetsChildrenStartAndNamesTheHost() throws {
        let world = try Self.world()
        let data = try FixtureDaemon.demoConfigJSON(claude: "/fake/claude", codex: "/fake/codex", world: world)
        let config = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((config["sessions"] as? [String: Any])?["planApproval"] as? String == "allow")
        #expect((config["host"] as? [String: Any])?["name"] as? String == "This MacBook Pro")
        #expect((config["claude"] as? [String: Any])?["binaryPath"] as? String == "/fake/claude")
        #expect((config["codex"] as? [String: Any])?["binaryPath"] as? String == "/fake/codex")
        #expect((config["remote"] as? [String: Any])?["enabled"] as? Bool == true)
    }

    @Test func aRealSimulatorDaemonRunsNoFakeSimulatorTools() {
        let home = URL(fileURLWithPath: "/tmp/h")
        let fake = FixtureDaemon.environment(home: home)
        let real = FixtureDaemon.environment(home: home, realSimulator: true)
        for key in ["PERCOLATOR_SIMCTL", "PERCOLATOR_SIM_WORKER", "PERCOLATOR_DEVICE_CHROME_ROOT", "PERCOLATOR_DEVICE_TYPES_ROOT"] {
            #expect(fake[key] != nil)
            #expect(real[key] == nil)
        }
        #expect(real["PERCOLATOR_HOME"] == "/tmp/h")
    }

    @Test func aQueuedSlotJobHasNoAdmission() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (id, fd) = try FixtureSlotJob.write(
            slotHome: temp.url, pid: 4242, worktree: "/w", project: "p", label: "Sock Ledger test", lines: [], now: Date(), admitted: false)
        defer { close(fd) }
        #expect(id == "xcode:1")
        let ticket = try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: temp.url.appending(path: "v1/pools/xcode/tickets/1-4242.json"))) as? [String: Any])
        #expect(ticket["admittedAt"] == nil)
        #expect(ticket["enqueuedAt"] != nil)
        let events = try String(contentsOf: temp.url.appending(path: "v1/live/xcode-1-4242/events.jsonl"), encoding: .utf8)
        #expect(events.split(separator: "\n").count == 1)
        #expect(events.contains(#""kind":"queued""#))
    }
}
