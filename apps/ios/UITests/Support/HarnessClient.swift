import Foundation

/// What a test asks the Mac-side harness for (`FixtureSpec` in PercolatorUIHarnessKit): a project and its sessions,
/// `sessions[0]` being the project's home session (named after the project).
struct FixtureSpec: Encodable {
    /// More projects (homes only) in one sidebar group, listed before `project` (#621).
    struct Group: Encodable {
        var name: String
        var projects: [String]
    }

    var project = "demo"
    var sessions = ["main"]
    /// Later session names archived once made (#892).
    var archived: [String] = []
    var group: Group?
    /// The recorded fake `claude`, and this turn run in the home session (#982; `FixtureSpec.FakeTurn` on the Mac side).
    var fakeClaudeTurn: FakeTurn?
    /// #796: the turn runs in every live session, not only the home one, its prompt naming the session ("Say hello to
    /// the phone in <name>").
    var turnInEverySession = false
    /// #1084: git repos made beside the project's, never added (Add Project has something to add).
    var folders: [String] = []
    /// Those of `folders` with made-up Claude Code conversations, most recent first (#1728).
    var usedFolders: [String] = []
    /// #708: a running job in the build/test queue, in the home session's checkout, its output `lines` (`Fixture.slotJobID`).
    var slotJob: SlotJob?

    struct SlotJob: Encodable {
        var label: String
        var lines: [String] = []
    }
    /// #441: paths left changed, uncommitted, in the project's checkout (`README.md` modified, others added): the home
    /// session's diff (worktree sessions see none).
    var changedFiles: [String] = []
    /// #1270: a child of the home session spawned by its agent (needs `fakeClaudeTurn`), its turn over and unreported (an
    /// unfinished child), `changedFiles` left uncommitted in its worktree.
    var child: Child?

    struct Child: Encodable {
        var name: String
        var changedFiles: [String] = []
    }

    /// #1422: a host panel printing `tree` (a view tree's JSON text), opened as a tab of the home session.
    var panel: Panel?

    struct Panel: Encodable {
        var name: String
        var title: String
        var tree: String
    }

    /// #1541: the project's committed `.percolator.json`: what it asks to run waits for approval.
    var committedConfig: String?
    /// #1394: every terminal's shell runs as this program, still saying `READY` and echoing.
    var terminalProgram: String?

    /// #1593: this later session's agent submitted its commit to the project's merge queue (`origin` = a bare folder in the
    /// fixture's home); it waits for the first approval. Needs `fakeClaudeTurn`.
    var queuedSession: String?
    /// #1593: the daemon's sample sidebar too (`DemoSidebarSeed`), merge queues included.
    var demoSidebar = false
    /// #1731: the project's setup command, which ended with exit code 3 in the first later session's new worktree.
    var failedSetup: String?
    /// #1732: what the home session's agent asks to add: a `url` to clone, one of `folders`, or a new project's `name`.
    /// Needs `fakeClaudeTurn`.
    var projectRequest: ProjectAsk?

    struct ProjectAsk: Encodable {
        var url: String?
        var folder: String?
        var name: String?
        var reason: String
    }

    enum FakeTurn: String, Encodable {
        /// "Say hello to the phone" -> "Hello from Claude."
        case text
        /// #984: past the snapshot budget (Load earlier), "Paragraph 1." ... "Paragraph 60.", then a `ToolSearch` line and
        /// the closing text ("TodoWrite isn't available …").
        case long
        /// #984: waits on "Which card layout do you prefer?" (Stacked / Side by side); answered -> "Stacked. …".
        case question
        /// #985: "Send the phone a link" -> "Read the manual first.", "the manual" linking to `ftp://example.com/manual.txt`.
        case link
        /// #847: five calls in a row (`toolu_g1`...`toolu_g5`, the third failed): group `tool-group-toolu_g1` of all five
        /// (#1291: the Edit `g5` included), then "Ran the checks: …".
        case toolRun
        /// #926: "First step" in progress, "Second step" pending, then "Planned the work in two steps."; the next prompt
        /// finishes both ("Finished both steps."), the one after only answers ("Nothing left to do.").
        case todos
        /// #926: one background command (`cmd1`) left running, then "Started the build in the background.".
        case backgroundTask
        /// #438: a Bash approval (`touch made-by-bash.txt`) waiting on the answer. Sent with `HarnessClient.prompt`
        /// once the app is linked (notifications are live only).
        case approval
        /// #479: the repo holds `docs/spec.md`, `docs/notes.md` and `shot.png` (240x160); a `Read` of `shot.png` (picture
        /// `tool-picture-toolu_read-0`), then "Read the spec and docs/notes.md.", the inline image, "THE-END-MARKER".
        case fileLinks

        var prompt: String {
            switch self {
            case .approval: "Ask the phone for approval"
            default: rawValue
            }
        }
    }
}

/// The harness's answer (`FixtureInfo`): one fresh `percolatord` on the Mac with the fixture and an open invitation.
struct Fixture: Decodable {
    struct Session: Decodable {
        var id: String
        var name: String
    }

    var id: String
    /// The invitation link (single use): `-PercolatorPairingLink` pairs the app with it.
    var link: String
    var hostID: String
    var project: String
    var sessions: [Session]
    var remotePort: UInt16
    /// The spec's queued job (`<pool>:<seq>`: `slots-row-<id>`), nil without one.
    var slotJobID: String?
    /// The project's workspace (#1636), never one of `sessions`.
    var workspaceID: String?
}

/// `queuedSession`'s queue on the Mac now (`FixtureQueueState`, #1593).
struct QueueState: Decodable {
    var queued: String?
    var finished: String?
    var pause: String?
    var asked: String?
    var approved: String?
    var archivesSession: Bool
    var isOnRemote: Bool
}

/// How a person-only request ended (`FixturePersonOutcome`, #1141).
struct PersonOutcome: Decodable, Equatable {
    /// `accepted` or `refused`.
    var outcome: String
    /// The refusal's `ProtocolError.Code` (`personDenied`, ...).
    var code: String?
}

enum HarnessError: Error, CustomStringConvertible {
    case notConfigured
    case refused(status: Int, message: String)

    var description: String {
        switch self {
        case .notConfigured:
            "PERCOLATOR_UI_HARNESS(_TOKEN) is not set: run the iOS UI tests through `scripts/test.sh --ui-ios` (it starts the harness)"
        case let .refused(status, message):
            "the harness answered \(status): \(message)"
        }
    }
}

/// Talks to `percolator-ui-harness` over the loopback the simulator shares with the Mac. Its port and bearer token
/// arrive as `TEST_RUNNER_PERCOLATOR_UI_HARNESS{,_TOKEN}` on xcodebuild's side (prefix stripped in the runner).
struct HarnessClient {
    let base: URL
    let token: String

    init(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard let port = environment["PERCOLATOR_UI_HARNESS"].flatMap(UInt16.init),
              let token = environment["PERCOLATOR_UI_HARNESS_TOKEN"], !token.isEmpty
        else { throw HarnessError.notConfigured }
        base = URL(string: "http://127.0.0.1:\(port)")!
        self.token = token
    }

    func start(_ spec: FixtureSpec) async throws -> Fixture {
        var request = URLRequest(url: base.appending(path: "daemons"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(spec)
        // A daemon start plus git and worktrees on a loaded Mac.
        request.timeoutInterval = 120
        let data = try await send(request, expecting: 200)
        return try JSONDecoder().decode(Fixture.self, from: data)
    }

    func stop(_ fixture: Fixture) async throws {
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)"))
        request.httpMethod = "DELETE"
        request.timeoutInterval = 60
        _ = try await send(request, expecting: 204)
    }

    /// Sends `text` to `session`'s agent (#438), adding one where there is none (a project's workspace, #1636); returns once the daemon took it (the turn runs on).
    func prompt(_ fixture: Fixture, session: String, text: String) async throws {
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/prompt"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["session": session, "text": text])
        request.timeoutInterval = 60
        _ = try await send(request, expecting: 204)
    }

    /// Opens `path`'s preview tab in `session` as a plain local client (#1173); returns once the daemon opened it.
    func openPreview(_ fixture: Fixture, session: String, path: String) async throws {
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/preview-open"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["session": session, "path": path])
        request.timeoutInterval = 60
        _ = try await send(request, expecting: 204)
    }

    /// Opens a browser tab at `url` in `session` as a plain local client (#1647); the fixture never shows its page.
    /// `held` (#1681): as after the person's Take Over.
    func openBrowser(_ fixture: Fixture, session: String, url: String, held: Bool = false) async throws {
        struct Open: Encodable {
            var session: String
            var url: String
            var held: Bool
        }
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/browser-open"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(Open(session: session, url: url, held: held))
        request.timeoutInterval = 60
        _ = try await send(request, expecting: 204)
    }

    /// `session`'s daemon layout's collapse and fractions now (#1263: what the iOS split must leave as the Mac had it).
    func layoutChrome(_ fixture: Fixture, session: String) async throws -> LayoutChrome {
        try JSONDecoder().decode(LayoutChrome.self, from: try await layout(fixture, session: session))
    }

    /// The kinds of `session`'s open tabs in the daemon now, main's then side's then bottom's (#1636).
    func openTabKinds(_ fixture: Fixture, session: String) async throws -> [String] {
        struct Tab: Decodable { var kind: String }
        struct Layout: Decodable {
            var main: [Tab]?
            var side: [Tab]?
            var bottom: [Tab]?
        }
        let layout = try JSONDecoder().decode(Layout.self, from: try await layout(fixture, session: session))
        return [layout.main, layout.side, layout.bottom].flatMap { $0 ?? [] }.map(\.kind)
    }

    private func layout(_ fixture: Fixture, session: String) async throws -> Data {
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/layout"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["session": session])
        request.timeoutInterval = 30
        return try await send(request, expecting: 200)
    }

    /// The part of a `SessionLayout` the Mac's columns read (the runner doesn't link the Protocol package).
    struct LayoutChrome: Decodable, Equatable {
        var sideCollapsed: Bool?
        var bottomCollapsed: Bool?
        var sideFraction: Double?
        var bottomFraction: Double?
    }

    /// A file of the fixture's `project` repo as on the Mac's disk now (#1173: an edit made on the phone, autosaved).
    func readFile(_ fixture: Fixture, project: String, path: String) async throws -> String {
        struct Content: Decodable { var text: String }
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/file"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["project": project, "path": path])
        request.timeoutInterval = 30
        let data = try await send(request, expecting: 200)
        return try JSONDecoder().decode(Content.self, from: data).text
    }

    /// `queuedSession`'s work (#1593): submitted again proposing `propose`, its seeded check let through (`finish`), or only
    /// read; the queue after that.
    @discardableResult
    func mergeQueue(_ fixture: Fixture, propose: String? = nil, finish: Bool = false) async throws -> QueueState {
        struct Step: Encodable {
            var propose: String?
            var finish: Bool
        }
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/merge-queue"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(Step(propose: propose, finish: finish))
        request.timeoutInterval = 60
        return try JSONDecoder().decode(QueueState.self, from: try await send(request, expecting: 200))
    }

    /// Asks the fixture's daemon to restart once idle, holding new prompts (#1248); returns once it answered.
    func restartWhenIdle(_ fixture: Fixture) async throws {
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/restart-when-idle"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        _ = try await send(request, expecting: 204)
    }

    /// Restarts the fixture's daemon with the person-only gate on, on the port the app paired with (#1141); pair first.
    func personGate(_ fixture: Fixture) async throws {
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/person-gate"))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        _ = try await send(request, expecting: 204)
    }

    /// A plain local client asks for a person-only change (#1141). Returns once it ends: after the person's answer in
    /// the app, so start it unstructured.
    func personAsk(_ fixture: Fixture) async throws -> PersonOutcome {
        var request = URLRequest(url: base.appending(path: "daemons/\(fixture.id)/person-ask"))
        request.httpMethod = "POST"
        // The request waits for the person (the test's tap), at most the daemon's 60 s.
        request.timeoutInterval = 120
        let data = try await send(request, expecting: 200)
        return try JSONDecoder().decode(PersonOutcome.self, from: data)
    }

    /// This simulator (`SIMULATOR_UDID`) at 9:41 with full bars, in `appearance` (`light`/`dark`): the marketing
    /// captures (#1185; the runner can't run simctl).
    /// `clearsStatusBar`: the real status bar back (teardown).
    func look(udid: String, appearance: String, clearsStatusBar: Bool = false) async throws {
        struct Look: Encodable {
            var appearance: String
            var clearsStatusBar: Bool
        }
        var request = URLRequest(url: base.appending(path: "simulators/\(udid)/look"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(Look(appearance: appearance, clearsStatusBar: clearsStatusBar))
        request.timeoutInterval = 60
        _ = try await send(request, expecting: 204)
    }

    /// A real notification for `bundleID` on this simulator (#1214, `SimulatorPush`): iOS shows `title`/`body` with
    /// `category`'s actions as the app registered them.
    func push(udid: String, bundleID: String, title: String, body: String, category: String, threadID: String) async throws {
        var request = URLRequest(url: base.appending(path: "simulators/\(udid)/push"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode([
            "bundleID": bundleID, "title": title, "body": body, "category": category, "threadID": threadID,
        ])
        request.timeoutInterval = 60
        _ = try await send(request, expecting: 204)
    }

    private func send(_ request: URLRequest, expecting status: Int) async throws -> Data {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == status else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? String(bytes: data, encoding: .utf8) ?? "\(data.count) bytes"
            throw HarnessError.refused(status: code, message: message)
        }
        return data
    }
}
