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
/// - `DELETE /daemons/<id>` → 204; 404 unknown id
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
        case ("DELETE", 2, "daemons"):
            let id = String(parts[1])
            return await fixtures.stop(id) ? HarnessResponse(status: 204) : .error(404, "no fixture \(id)")
        case (_, 1, "daemons"), (_, 2, "daemons"):
            return .error(405, "\(request.method) \(path)")
        default:
            return .error(404, "no route \(request.method) \(path)")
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
