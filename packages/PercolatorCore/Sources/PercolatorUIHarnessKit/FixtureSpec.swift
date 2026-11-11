import Foundation

/// What a test asks the harness for (`POST /daemons` body): a project of that name with these sessions. `sessions[0]`
/// is the project's home session (`project.add` makes it, named after the project); every later name is a new worktree
/// session. Missing keys take the defaults.
public struct FixtureSpec: Codable, Equatable, Sendable {
    public static let maxSessions = 8

    public var project: String
    public var sessions: [String]

    public init(project: String = "demo", sessions: [String] = ["main"]) {
        self.project = project
        self.sessions = sessions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        project = try container.decodeIfPresent(String.self, forKey: .project) ?? "demo"
        sessions = try container.decodeIfPresent([String].self, forKey: .sessions) ?? ["main"]
    }

    /// Why the spec can't be built, nil when it can: names become directory and branch names, so only `[A-Za-z0-9._-]`,
    /// 1-64 characters, not starting with `.` or `-`; 1...`maxSessions` sessions, no duplicates.
    public var problem: String? {
        if let reason = Self.nameProblem(project) { return "project: \(reason)" }
        guard (1...Self.maxSessions).contains(sessions.count) else { return "sessions: 1...\(Self.maxSessions) names" }
        for name in sessions {
            if let reason = Self.nameProblem(name) { return "session \"\(name)\": \(reason)" }
        }
        guard Set(sessions).count == sessions.count else { return "sessions: duplicate names" }
        return nil
    }

    static func nameProblem(_ name: String) -> String? {
        guard (1...64).contains(name.count) else { return "1-64 characters" }
        guard name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return "only letters, digits, . _ -" }
        guard !name.hasPrefix("."), !name.hasPrefix("-") else { return "must not start with . or -" }
        return nil
    }

    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
}

/// The harness's answer to `POST /daemons`: everything a UI test needs to pair the app and find the fixture.
public struct FixtureInfo: Codable, Equatable, Sendable {
    public struct SessionInfo: Codable, Equatable, Sendable {
        /// Host-qualified (`host:local`).
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// The harness's handle for `DELETE /daemons/<id>`.
    public var id: String
    /// The invitation link (`percolator-dev://pair?…`): single use, 5 min.
    public var link: String
    /// The daemon's host id (`host.json`), unique per fixture.
    public var hostID: String
    public var project: String
    /// Home first, then the worktrees in spec order.
    public var sessions: [SessionInfo]
    /// The remote listener's loopback port.
    public var remotePort: UInt16

    public init(id: String, link: String, hostID: String, project: String, sessions: [SessionInfo], remotePort: UInt16) {
        self.id = id
        self.link = link
        self.hostID = hostID
        self.project = project
        self.sessions = sessions
        self.remotePort = remotePort
    }
}
