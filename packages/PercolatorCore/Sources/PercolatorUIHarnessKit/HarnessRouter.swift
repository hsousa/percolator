import Foundation

/// One HTTP request as the harness server read it.
public struct HarnessRequest: Sendable {
    public var method: String
    public var path: String
    public var body: Data

    public init(method: String, path: String, body: Data = Data()) {
        self.method = method
        self.path = path
        self.body = body
    }
}

public struct HarnessResponse: Equatable, Sendable {
    public var status: Int
    /// JSON (an error is `{"error": "..."}`), empty for 204.
    public var body: Data

    public init(status: Int, body: Data = Data()) {
        self.status = status
        self.body = body
    }

    static func error(_ status: Int, _ message: String) -> HarnessResponse {
        HarnessResponse(status: status, body: (try? JSONEncoder().encode(["error": message])) ?? Data())
    }
}

/// The harness's routes:
/// - `GET /health` → 200 `{}`
/// - `POST /daemons` (`FixtureSpec` JSON, empty body = defaults) → 200 `FixtureInfo`; 400 bad spec; 500 start failed
/// - `POST /daemons/demo` (`DemoSceneOptions` JSON, empty body = all on) → 200 `DemoSceneInfo` (#1182); 400 bad body;
///   500 seed failed
/// - `DELETE /daemons/<id>` → 204; 404 unknown id
/// - `POST /daemons/<id>/prompt` (`FixturePrompt` JSON) → 204 once the session's agent took it (#438: a turn started
///   after the app is linked, whose pushes are live only); 400 bad body; 404 unknown id; 500 failed
/// - `POST /daemons/<id>/person-gate` → 204 once the fixture's daemon runs again with the person-only gate on, on the
///   port the app paired with (#1141; pair first: the gate makes pairing person-only); 404 unknown id; 500 failed
/// - `POST /daemons/<id>/person-ask` → 200 `FixturePersonOutcome` once a plain local client's person-only request ends
///   (after the paired app's answer, #1141); 404 unknown id; 500 failed
/// - `POST /daemons/<id>/file` (`FixtureFileRead` JSON) → 200 `FixtureFileContent`: a repo file as on disk now (#1173,
///   an edit made on the phone); 400 bad body; 404 unknown id; 500 missing or unreadable
/// - `POST /daemons/<id>/preview-open` (`FixturePreviewOpen` JSON) → 204 once the daemon opened the tab (#1173); 400 bad
///   body; 404 unknown id; 500 failed
/// - `POST /daemons/<id>/browser-open` (`FixtureBrowserOpen` JSON) → 204 once the daemon opened the tab (#1647); 400 bad
///   body; 404 unknown id; 500 failed
/// - `POST /daemons/<id>/layout` (`FixtureLayoutRead` JSON) → 200 `SessionLayout`: the session's daemon layout now
///   (#1263: the iOS split leaves it untouched); 400 bad body; 404 unknown id; 500 failed
/// - `POST /daemons/<id>/restart-when-idle` → 204 once the fixture's daemon drains holding new prompts (#1248: what a
///   paired device sees while its host waits to restart); 404 unknown id; 500 failed
/// - `POST /daemons/<id>/merge-queue` (`FixtureQueueStep` JSON, empty body = only read) → 200 `FixtureQueueState` after the
///   step (#1593: `FixtureSpec.queuedSession`'s work); 400 bad body; 404 unknown id; 500 failed
/// - `POST /simulators/<udid>/look` (`SimulatorLook` JSON) → 204 once the simulator shows 9:41 and that appearance
///   (#1185, iOS captures; any canonical udid: the token holder names its own simulator); 400 bad udid or body;
///   500 simctl failed
/// - `POST /simulators/<udid>/push` (`SimulatorPush` JSON) → 204 once `simctl push` delivered it to the app (#1214, iOS
///   captures); 400 bad udid or body; 500 simctl failed
/// Anything else: 404 (unknown path) or 405 (known path, other method).
public struct HarnessRouter: Sendable {
    let fixtures: any FixtureProvider

    public init(fixtures: any FixtureProvider) {
        self.fixtures = fixtures
    }

    public func handle(_ request: HarnessRequest) async -> HarnessResponse {
        let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        switch (request.method, parts.count, parts.first) {
        case ("GET", 1, "health"):
            return HarnessResponse(status: 200, body: Data("{}".utf8))
        case (_, 1, "health"):
            return .error(405, "\(request.method) \(path)")
        case ("POST", 1, "daemons"):
            return await start(request.body)
        case ("POST", 2, "daemons") where parts[1] == "demo":
            return await startDemo(request.body)
        case ("DELETE", 2, "daemons"):
            let id = String(parts[1])
            return await fixtures.stop(id) ? HarnessResponse(status: 204) : .error(404, "no fixture \(id)")
        case ("POST", 3, "daemons") where parts[2] == "prompt":
            return await prompt(String(parts[1]), request.body)
        case ("POST", 3, "daemons") where parts[2] == "person-gate":
            return await personGate(String(parts[1]))
        case ("POST", 3, "daemons") where parts[2] == "person-ask":
            return await personAsk(String(parts[1]))
        case ("POST", 3, "daemons") where parts[2] == "file":
            return await readFile(String(parts[1]), request.body)
        case ("POST", 3, "daemons") where parts[2] == "preview-open":
            return await openPreview(String(parts[1]), request.body)
        case ("POST", 3, "daemons") where parts[2] == "browser-open":
            return await openBrowser(String(parts[1]), request.body)
        case ("POST", 3, "daemons") where parts[2] == "layout":
            return await layout(String(parts[1]), request.body)
        case ("POST", 3, "daemons") where parts[2] == "restart-when-idle":
            return await restartWhenIdle(String(parts[1]))
        case ("POST", 3, "daemons") where parts[2] == "merge-queue":
            return await mergeQueue(String(parts[1]), request.body)
        case (_, 3, "daemons") where ["merge-queue", "prompt", "person-gate", "person-ask", "file", "preview-open", "browser-open", "layout", "restart-when-idle"].contains(parts[2]):
            return .error(405, "\(request.method) \(path)")
        case ("POST", 3, "simulators") where parts[2] == "look":
            return await look(String(parts[1]), request.body)
        case ("POST", 3, "simulators") where parts[2] == "push":
            return await push(String(parts[1]), request.body)
        case (_, 3, "simulators") where ["look", "push"].contains(parts[2]):
            return .error(405, "\(request.method) \(path)")
        case (_, 1, "daemons"), (_, 2, "daemons"):
            return .error(405, "\(request.method) \(path)")
        default:
            return .error(404, "no route \(request.method) \(path)")
        }
    }

    private func prompt(_ id: String, _ body: Data) async -> HarnessResponse {
        let prompt: FixturePrompt
        do {
            prompt = try JSONDecoder().decode(FixturePrompt.self, from: body)
        } catch {
            return .error(400, "invalid prompt JSON: \(error)")
        }
        if let problem = prompt.problem { return .error(400, problem) }
        do {
            return try await fixtures.prompt(id, prompt) ? HarnessResponse(status: 204) : .error(404, "no fixture \(id)")
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func readFile(_ id: String, _ body: Data) async -> HarnessResponse {
        let read: FixtureFileRead
        do {
            read = try JSONDecoder().decode(FixtureFileRead.self, from: body)
        } catch {
            return .error(400, "invalid file JSON: \(error)")
        }
        if let problem = read.problem { return .error(400, problem) }
        do {
            guard let content = try await fixtures.readFile(id, read) else { return .error(404, "no fixture \(id)") }
            return HarnessResponse(status: 200, body: try JSONEncoder().encode(content))
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func layout(_ id: String, _ body: Data) async -> HarnessResponse {
        let read: FixtureLayoutRead
        do {
            read = try JSONDecoder().decode(FixtureLayoutRead.self, from: body)
        } catch {
            return .error(400, "invalid layout JSON: \(error)")
        }
        if let problem = read.problem { return .error(400, problem) }
        do {
            guard let layout = try await fixtures.layout(id, read) else { return .error(404, "no fixture \(id)") }
            return HarnessResponse(status: 200, body: try JSONEncoder().encode(layout))
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func openPreview(_ id: String, _ body: Data) async -> HarnessResponse {
        let open: FixturePreviewOpen
        do {
            open = try JSONDecoder().decode(FixturePreviewOpen.self, from: body)
        } catch {
            return .error(400, "invalid preview-open JSON: \(error)")
        }
        if let problem = open.problem { return .error(400, problem) }
        do {
            return try await fixtures.openPreview(id, open) ? HarnessResponse(status: 204) : .error(404, "no fixture \(id)")
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func openBrowser(_ id: String, _ body: Data) async -> HarnessResponse {
        let open: FixtureBrowserOpen
        do {
            open = try JSONDecoder().decode(FixtureBrowserOpen.self, from: body)
        } catch {
            return .error(400, "invalid browser-open JSON: \(error)")
        }
        if let problem = open.problem { return .error(400, problem) }
        do {
            return try await fixtures.openBrowser(id, open) ? HarnessResponse(status: 204) : .error(404, "no fixture \(id)")
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func personGate(_ id: String) async -> HarnessResponse {
        do {
            return try await fixtures.personGate(id) ? HarnessResponse(status: 204) : .error(404, "no fixture \(id)")
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func restartWhenIdle(_ id: String) async -> HarnessResponse {
        do {
            return try await fixtures.restartWhenIdle(id) ? HarnessResponse(status: 204) : .error(404, "no fixture \(id)")
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func mergeQueue(_ id: String, _ body: Data) async -> HarnessResponse {
        let step: FixtureQueueStep
        do {
            step = body.isEmpty ? FixtureQueueStep() : try JSONDecoder().decode(FixtureQueueStep.self, from: body)
        } catch {
            return .error(400, "invalid merge-queue JSON: \(error)")
        }
        do {
            guard let state = try await fixtures.mergeQueue(id, step) else { return .error(404, "no fixture \(id)") }
            return HarnessResponse(status: 200, body: try JSONEncoder().encode(state))
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func personAsk(_ id: String) async -> HarnessResponse {
        do {
            guard let outcome = try await fixtures.personAsk(id) else { return .error(404, "no fixture \(id)") }
            return HarnessResponse(status: 200, body: try JSONEncoder().encode(outcome))
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func look(_ udid: String, _ body: Data) async -> HarnessResponse {
        guard SimulatorLook.isUDID(udid) else { return .error(400, "not a simulator udid: \(udid)") }
        let look: SimulatorLook
        do {
            look = try JSONDecoder().decode(SimulatorLook.self, from: body)
        } catch {
            return .error(400, "invalid look JSON: \(error)")
        }
        if let problem = look.problem { return .error(400, problem) }
        do {
            try await fixtures.look(udid: udid, look)
            return HarnessResponse(status: 204)
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func push(_ udid: String, _ body: Data) async -> HarnessResponse {
        guard SimulatorLook.isUDID(udid) else { return .error(400, "not a simulator udid: \(udid)") }
        let push: SimulatorPush
        do {
            push = try JSONDecoder().decode(SimulatorPush.self, from: body)
        } catch {
            return .error(400, "invalid push JSON: \(error)")
        }
        if let problem = push.problem { return .error(400, problem) }
        do {
            try await fixtures.push(udid: udid, push)
            return HarnessResponse(status: 204)
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func startDemo(_ body: Data) async -> HarnessResponse {
        let options: DemoSceneOptions
        do {
            options = body.isEmpty ? DemoSceneOptions() : try JSONDecoder().decode(DemoSceneOptions.self, from: body)
        } catch {
            return .error(400, "invalid demo options JSON: \(error)")
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return HarnessResponse(status: 200, body: try encoder.encode(try await fixtures.startDemo(options)))
        } catch {
            return .error(500, String(describing: error))
        }
    }

    private func start(_ body: Data) async -> HarnessResponse {
        let spec: FixtureSpec
        do {
            spec = body.isEmpty ? FixtureSpec() : try JSONDecoder().decode(FixtureSpec.self, from: body)
        } catch {
            return .error(400, "invalid spec JSON: \(error)")
        }
        if let problem = spec.problem { return .error(400, problem) }
        do {
            let info = try await fixtures.start(spec)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return HarnessResponse(status: 200, body: try encoder.encode(info))
        } catch {
            return .error(500, String(describing: error))
        }
    }
}
