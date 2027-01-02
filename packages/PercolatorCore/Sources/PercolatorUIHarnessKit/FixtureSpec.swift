import Foundation

/// What a test asks the harness for (`POST /daemons` body): a project of that name with these sessions. `sessions[0]`
/// is a root session named after the project; every later name is a new worktree session. `group` (#621): more
/// projects (each with one root session named after it) in one sidebar group, listed before `project`, which
/// stays top-level. `archived` (#892): later session names archived once made (a project page's history). `fakeClaudeTurn`
/// (#982): `claude` is the recorded fake (`fake-claude`) and the root session's agent has run that turn (`FakeTurn`).
/// `folders` (#1084): git repos made beside the project's, never added (Add Project has something to add); `shop/api` (#1727)
/// is one in the plain folder `shop`.
/// `changedFiles` (#441): paths left changed, uncommitted, in the project's checkout: the root session's diff (worktree
/// sessions see none).
/// Missing keys take the defaults.
public struct FixtureSpec: Codable, Equatable, Sendable {
    public static let maxSessions = 8
    public static let maxGroupProjects = 4
    public static let maxFolders = 4
    public static let maxChangedFiles = 40
    /// How many lines each changed file gets (a card taller than a phone's screen when wrapped).
    public static let changedFileLines = 40

    public struct Group: Codable, Equatable, Sendable {
        public var name: String
        public var projects: [String]

        public init(name: String, projects: [String]) {
            self.name = name
            self.projects = projects
        }
    }

    public var project: String
    public var sessions: [String]
    public var group: Group?
    public var archived: [String]
    public var fakeClaudeTurn: FakeTurn?
    /// #796: `fakeClaudeTurn` runs in every live session, not only the root one (a switch between two transcripts).
    public var turnInEverySession: Bool
    public var folders: [String]
    /// #1728: those of `folders` with made-up Claude Code conversations in the fixture's own home, most recent first.
    public var usedFolders: [String]
    /// #441: paths left changed in the project's (root session's) checkout, uncommitted (`README.md` modified, any other
    /// path added).
    public var changedFiles: [String]
    /// #708: a running job in the daemon's build/test queue, in the root session's checkout (`FixtureInfo.slotJobID`).
    public var slotJob: SlotJob?
    /// #1270: a child of the root session, spawned by its agent (`session.spawn` on the agent's tool token, so it needs
    /// `fakeClaudeTurn`), renamed `name`, its turn (`FakeTurn.text`) over and unreported: an unfinished child. Its
    /// `changedFiles` are left uncommitted in its worktree (archiving it would lose work).
    public var child: Child?
    /// #1422: a host panel (`<home>/panels/<name>`) that prints `tree` (a view tree's JSON text), opened as a tab of the
    /// root session.
    public var panel: Panel?

    /// #1541: the project's committed `.percolator.json` (a JSON object's text): what it asks to run waits for approval.
    public var committedConfig: String?

    /// #1394: every terminal's shell runs as this program (`TerminalInfo.program`), still saying `READY` and echoing.
    public var terminalProgram: String?

    /// #1593: this later session's work, one commit on its branch, submitted to the project's merge queue by its agent (so
    /// it needs `fakeClaudeTurn`, which that session runs too) and waiting for the first approval. The project's `origin` is
    /// a bare folder in the fixture's home; the proposed command waits until `POST /daemons/<id>/merge-queue` finishes it.
    public var queuedSession: String?
    /// #1593: the daemon also seeds its sample sidebar (`DemoSidebarSeed`, DEBUG daemons only), merge queues included.
    public var demoSidebar: Bool

    /// #1731: the project's setup command, which ended with `failedSetupExitCode` in the first later session's new worktree
    /// (the scripted shell fails, the command never runs): the project's setup is broken.
    public var failedSetup: String?
    public static let failedSetupExitCode = 3

    /// #1732: what the root session's agent asks the person to add (`session.requestProject` on its tool token, so it needs
    /// `fakeClaudeTurn`). A clone's `https://git.test/acme/<folder>` comes from `folders`.
    public var projectRequest: ProjectAsk?

    /// One of `url` (clone), `folder` (one of `folders`) or else `name` alone (a new project).
    public struct ProjectAsk: Codable, Equatable, Sendable {
        public var url: String?
        public var folder: String?
        public var name: String?
        public var reason: String

        public init(url: String? = nil, folder: String? = nil, name: String? = nil, reason: String) {
            self.url = url
            self.folder = folder
            self.name = name
            self.reason = reason
        }
    }

    public struct Panel: Codable, Equatable, Sendable {
        public static let maxTreeBytes = 64 * 1024

        public var name: String
        public var title: String
        public var tree: String

        public init(name: String, title: String, tree: String) {
            self.name = name
            self.title = title
            self.tree = tree
        }
    }

    public struct Child: Codable, Equatable, Sendable {
        public var name: String
        public var changedFiles: [String]

        public init(name: String, changedFiles: [String] = []) {
            self.name = name
            self.changedFiles = changedFiles
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            changedFiles = try container.decodeIfPresent([String].self, forKey: .changedFiles) ?? []
        }
    }

    /// A job queued the way `xcslot` would: an admitted ticket owned by a `sleep` the fixture ends on stop, and a live
    /// timeline (`live/<pool>-<seq>-<pid>/`) whose lock the fixture holds, its output `lines`.
    public struct SlotJob: Codable, Equatable, Sendable {
        public static let maxLines = 200

        public var label: String
        public var lines: [String]

        public init(label: String, lines: [String] = []) {
            self.label = label
            self.lines = lines
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            label = try container.decode(String.self, forKey: .label)
            lines = try container.decodeIfPresent([String].self, forKey: .lines) ?? []
        }
    }
    /// The turn the fake `claude` replays, picked by the prompt the fixture sends (`fake-claude` matches it).
    public enum FakeTurn: String, Codable, Sendable {
        /// The recorded text turn: "Hello from Claude.".
        case text
        /// #984: six 1 MB thinking items (past the 4 MiB snapshot budget: Load earlier), then `longParagraphs` text
        /// items "Paragraph <n>." (taller than a screen), then the recorded thinking-and-tool turn (a `ToolSearch` line).
        case long
        /// #984: the recorded `AskUserQuestion` turn ("Which card layout do you prefer?", Stacked / Side by side),
        /// waiting on the answer; the seed returns while it waits.
        case question
        /// #985: one finished reply, `linkReply`, holding a non-web (`ftp:`) Markdown link: a tap asks first.
        case link
        /// #847: five tool calls in a row (`toolu_g1`...`toolu_g5`: Bash, Read, a failed Bash, Bash = group
        /// `tool-group-toolu_g1`; then an Edit, a step of the same group since #1291), then "Ran the checks …".
        case toolRun
        /// #926: a task list ("First step" in progress, "Second step" pending), "Planned the work in two steps."; the
        /// next prompt sent finishes both ("Finished both steps."), the one after only answers ("Nothing left to do.").
        case todos
        /// #926: one background command (`cmd1`, "Run the build") left running, "Started the build in the background.".
        case backgroundTask
        /// #438: the recorded Bash approval (`touch made-by-bash.txt`), waiting on the answer, then the rest of the turn.
        /// Meant for `POST /daemons/<id>/prompt` (pushes are live only); as a seed it returns while it waits.
        case approval
        /// #479: the repo also holds `fileLinksFiles` (committed); the turn reads `shot.png` (a `Read` whose result carries
        /// the picture, `tool-picture-toolu_read-0`), then answers `fileLinksReply`: a link to `docs/spec.md`, the code
        /// span `docs/notes.md` and the inline image `shot.png`.
        case fileLinks

        public static let longParagraphs = 60
        /// What `fake-claude` replies to `.fileLinks` (kept in step with it).
        public static let fileLinksReply = "Read [the spec](docs/spec.md) and `docs/notes.md`.\n\n![Screenshot](shot.png)\n\nTHE-END-MARKER"
        /// A 240x160 solid PNG: `shot.png` of `.fileLinks` (fake-claude sends the file it finds, base64).
        public static let fileLinksPicture = Data(base64Encoded: """
            iVBORw0KGgoAAAANSUhEUgAAAPAAAACgCAIAAAC9uXYyAAABRElEQVR42u3SQQ0AAAjEsPOEQdSiAxV8SJMqWJbqgTciAYYGQ4Oh\
            wdAYGgwNhgZDg6ExNBgaDA2GBkNjaDA0GBoMDYbG0GBoMDQYGgyNocHQYGgwNBgaQ4OhwdBgaDA0hgZDg6HB0BgaDA2GBkODoTE0\
            GBoMDYYGQ2NoMDQYGgwNhsbQYGgwNBgaDI2hwdBgaDA0GBpDg6HB0GBoMDSGBkODocHQYGgMDYYGQ4OhMTQYGgwNhgZDY2gwNBga\
            DA2GxtBgaDA0GBoMjaHB0GBoMDQYGkODocHQYGgwNIYGQ4OhwdBgaAwNhgZDg6ExtAoYGgwNhgZDY2gwNBgaDA2GxtBgaDA0GBoM\
            jaHB0GBoMDQYGkODocHQYGgwNIYGQ4OhwdBgaAwNhgZDg6HB0BgaDA2GBkNjaDA0GBoMDYbG0GBoMDTcWETRtAL9FBKJAAAAAElF\
            TkSuQmCC
            """)!
        /// The files `.fileLinks` puts in the repo, by repo-relative path.
        public static var fileLinksFiles: [String: Data] {
            ["docs/spec.md": Data("# Spec\n\nThe spec.\n".utf8), "docs/notes.md": Data("# Notes\n".utf8), "shot.png": fileLinksPicture]
        }
        /// What `fake-claude` replies to `.link` (kept in step with it).
        public static let linkReply = "Read [the manual](ftp://example.com/manual.txt) first."

        public var prompt: String {
            switch self {
            case .text: "Say hello to the phone"
            case .long: "Tell the phone a long story"
            case .question: "Ask the phone a question"
            case .link: "Send the phone a link"
            case .toolRun: "Run some tools on the phone"
            case .todos: "Plan the work on the phone"
            case .backgroundTask: "Build it in the background on the phone"
            case .approval: "Ask the phone for approval"
            case .fileLinks: "Show the phone some files"
            }
        }
    }

    public init(
        project: String = "demo", sessions: [String] = ["main"], group: Group? = nil, archived: [String] = [],
        fakeClaudeTurn: FakeTurn? = nil, turnInEverySession: Bool = false, folders: [String] = [], slotJob: SlotJob? = nil,
        changedFiles: [String] = [], child: Child? = nil, panel: Panel? = nil,
        committedConfig: String? = nil, terminalProgram: String? = nil, queuedSession: String? = nil, demoSidebar: Bool = false,
        failedSetup: String? = nil, projectRequest: ProjectAsk? = nil, usedFolders: [String] = []
    ) {
        self.projectRequest = projectRequest
        self.usedFolders = usedFolders
        self.failedSetup = failedSetup
        self.queuedSession = queuedSession
        self.demoSidebar = demoSidebar
        self.terminalProgram = terminalProgram
        self.committedConfig = committedConfig
        self.panel = panel
        self.child = child
        self.changedFiles = changedFiles
        self.slotJob = slotJob
        self.folders = folders
        self.fakeClaudeTurn = fakeClaudeTurn
        self.turnInEverySession = turnInEverySession
        self.project = project
        self.sessions = sessions
        self.group = group
        self.archived = archived
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        project = try container.decodeIfPresent(String.self, forKey: .project) ?? "demo"
        sessions = try container.decodeIfPresent([String].self, forKey: .sessions) ?? ["main"]
        group = try container.decodeIfPresent(Group.self, forKey: .group)
        archived = try container.decodeIfPresent([String].self, forKey: .archived) ?? []
        fakeClaudeTurn = try container.decodeIfPresent(FakeTurn.self, forKey: .fakeClaudeTurn)
        turnInEverySession = try container.decodeIfPresent(Bool.self, forKey: .turnInEverySession) ?? false
        folders = try container.decodeIfPresent([String].self, forKey: .folders) ?? []
        usedFolders = try container.decodeIfPresent([String].self, forKey: .usedFolders) ?? []
        changedFiles = try container.decodeIfPresent([String].self, forKey: .changedFiles) ?? []
        slotJob = try container.decodeIfPresent(SlotJob.self, forKey: .slotJob)
        child = try container.decodeIfPresent(Child.self, forKey: .child)
        panel = try container.decodeIfPresent(Panel.self, forKey: .panel)
        committedConfig = try container.decodeIfPresent(String.self, forKey: .committedConfig)
        terminalProgram = try container.decodeIfPresent(String.self, forKey: .terminalProgram)
        queuedSession = try container.decodeIfPresent(String.self, forKey: .queuedSession)
        demoSidebar = try container.decodeIfPresent(Bool.self, forKey: .demoSidebar) ?? false
        failedSetup = try container.decodeIfPresent(String.self, forKey: .failedSetup)
        projectRequest = try container.decodeIfPresent(ProjectAsk.self, forKey: .projectRequest)
    }

    /// The prompt the fixture sends `session`'s agent (nil without a turn). #796: with `turnInEverySession` it names the
    /// session (the fake matches the turn's prompt as a substring).
    public func prompt(inSession session: String) -> String? {
        guard let turn = fakeClaudeTurn else { return nil }
        return turnInEverySession ? "\(turn.prompt) in \(session)" : turn.prompt
    }

    /// Why the spec can't be built, nil when it can: names become directory and branch names, so only `[A-Za-z0-9._-]`,
    /// 1-64 characters, not starting with `.` or `-`; 1...`maxSessions` sessions, no duplicates; a group's
    /// 1...`maxGroupProjects` projects likewise, none named as `project`; `archived` names later sessions, each once; a
    /// `slotJob` label of 1-64 characters, at most `SlotJob.maxLines` lines; a `child` only with `fakeClaudeTurn`, named
    /// as no session or project is, its changed files as `changedFiles`; a `panel` named by the same rules, titled 1-64
    /// characters, its tree a JSON object of at most `Panel.maxTreeBytes`; a `committedConfig` that is a JSON object; a
    /// `terminalProgram` named by the same rules (it lands in the shell's script); a `queuedSession` that is a later, live
    /// session, only with `fakeClaudeTurn`; a `failedSetup` of 1-200 characters, only with a later session; a
    /// `projectRequest` only with `fakeClaudeTurn`, for one thing, its `folder` one of `folders`.
    public var problem: String? {
        if let reason = Self.nameProblem(project) { return "project: \(reason)" }
        guard (1...Self.maxSessions).contains(sessions.count) else { return "sessions: 1...\(Self.maxSessions) names" }
        for name in sessions {
            if let reason = Self.nameProblem(name) { return "session \"\(name)\": \(reason)" }
        }
        guard Set(sessions).count == sessions.count else { return "sessions: duplicate names" }
        guard Set(archived).count == archived.count, Set(archived).isSubset(of: sessions.dropFirst()) else {
            return "archived: later session names, each once"
        }
        if let group, let problem = groupProblem(group) { return problem }
        if let slotJob {
            guard (1...64).contains(slotJob.label.count) else { return "slotJob label: 1-64 characters" }
            guard slotJob.lines.count <= SlotJob.maxLines else { return "slotJob lines: at most \(SlotJob.maxLines)" }
        }
        if let reason = foldersProblem ?? Self.changedFilesProblem(changedFiles) ?? childProblem ?? panelProblem { return reason }
        if let terminalProgram, let reason = Self.nameProblem(terminalProgram) { return "terminalProgram: \(reason)" }
        return committedConfigProblem ?? queuedSessionProblem ?? failedSetupProblem ?? projectRequestProblem
    }

    private var projectRequestProblem: String? {
        guard let projectRequest else { return nil }
        guard fakeClaudeTurn != nil else { return "projectRequest: needs fakeClaudeTurn (its agent asks)" }
        if let folder = projectRequest.folder {
            return projectRequest.url == nil && folders.contains(folder) ? nil : "projectRequest folder: one of folders, without a url"
        }
        return projectRequest.url ?? projectRequest.name == nil ? "projectRequest: a url, a folder or a name" : nil
    }

    private var failedSetupProblem: String? {
        guard let failedSetup else { return nil }
        guard (1...200).contains(failedSetup.count) else { return "failedSetup: 1-200 characters" }
        return sessions.count > 1 ? nil : "failedSetup: needs a later session (it fails in its worktree)"
    }

    private var queuedSessionProblem: String? {
        guard let queuedSession else { return nil }
        guard fakeClaudeTurn != nil else { return "queuedSession: needs fakeClaudeTurn (its agent submits)" }
        guard terminalProgram == nil else { return "queuedSession: no terminalProgram (the queue's commands need a real shell)" }
        return sessions.dropFirst().contains(queuedSession) && !archived.contains(queuedSession) ? nil : "queuedSession: a later live session's name"
    }

    private var committedConfigProblem: String? {
        guard let committedConfig else { return nil }
        let isObject = (try? JSONSerialization.jsonObject(with: Data(committedConfig.utf8))) is [String: Any]
        return isObject ? nil : "committedConfig: a JSON object"
    }

    private var panelProblem: String? {
        guard let panel else { return nil }
        if let reason = Self.nameProblem(panel.name) { return "panel: \(reason)" }
        guard (1...64).contains(panel.title.count) else { return "panel title: 1-64 characters" }
        let tree = Data(panel.tree.utf8)
        guard tree.count <= Panel.maxTreeBytes else { return "panel tree: at most \(Panel.maxTreeBytes) bytes" }
        guard (try? JSONSerialization.jsonObject(with: tree)) is [String: Any] else { return "panel tree: a JSON object" }
        return nil
    }

    private var childProblem: String? {
        guard let child else { return nil }
        guard fakeClaudeTurn != nil else { return "child: needs fakeClaudeTurn (its parent's agent spawns it)" }
        if let reason = Self.nameProblem(child.name) { return "child: \(reason)" }
        guard !([project] + sessions + (group?.projects ?? [])).contains(child.name) else {
            return "child: a session's or a project's name"
        }
        return Self.changedFilesProblem(child.changedFiles).map { "child \($0)" }
    }

    /// Changed files: 0...`maxChangedFiles` relative paths, each once, every component a valid name (never
    /// absolute, `..` or `.git`: no component starts with `.`), none under another changed file or README.md.
    private static func changedFilesProblem(_ changedFiles: [String]) -> String? {
        guard changedFiles.count <= Self.maxChangedFiles else { return "changedFiles: 0...\(Self.maxChangedFiles) paths" }
        guard Set(changedFiles).count == changedFiles.count else { return "changedFiles: duplicate paths" }
        for path in changedFiles {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if let reason = parts.lazy.compactMap(Self.nameProblem).first { return "changed file \"\(path)\": \(reason)" }
        }
        // Each path is a file: never the folder of another, nor under the committed README.md.
        let files = Set(changedFiles + ["README.md"])
        for path in changedFiles where files.contains(where: { path.hasPrefix($0 + "/") }) {
            return "changed file \"\(path)\": under another file"
        }
        return nil
    }

    /// Folders: 0...`maxFolders` new names, or `folder/name`, each once, none a project's, none in another.
    private var foldersProblem: String? {
        guard folders.count <= Self.maxFolders else { return "folders: 0...\(Self.maxFolders) names" }
        for name in folders {
            let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count <= 2 else { return "folder \"\(name)\": at most one folder around it" }
            if let reason = parts.lazy.compactMap(Self.nameProblem).first { return "folder \"\(name)\": \(reason)" }
            if parts.count == 2, ([project] + (group?.projects ?? []) + folders).contains(parts[0]) { return "folder \"\(name)\": in another repository" }
        }
        let projects = [project] + (group?.projects ?? [])
        guard Set(folders).count == folders.count, Set(folders).isDisjoint(with: projects) else {
            return "folders: duplicate or project names"
        }
        guard Set(usedFolders).count == usedFolders.count, Set(usedFolders).isSubset(of: folders) else {
            return "usedFolders: names of folders, each once"
        }
        return nil
    }

    private func groupProblem(_ group: Group) -> String? {
        if let reason = Self.nameProblem(group.name) { return "group: \(reason)" }
        guard (1...Self.maxGroupProjects).contains(group.projects.count) else {
            return "group projects: 1...\(Self.maxGroupProjects) names"
        }
        for name in group.projects {
            if let reason = Self.nameProblem(name) { return "group project \"\(name)\": \(reason)" }
        }
        guard Set(group.projects + [project]).count == group.projects.count + 1 else { return "group projects: duplicate names" }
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
    /// #708: the spec's queued job (`<pool>:<seq>`, the `slots-row-<id>` row), nil without one.
    public var slotJobID: String?
    /// The project's workspace (#1636, ADR 0067), never one of `sessions`.
    public var workspaceID: String?

    public init(
        id: String, link: String, hostID: String, project: String, sessions: [SessionInfo], remotePort: UInt16, slotJobID: String? = nil,
        workspaceID: String? = nil
    ) {
        self.workspaceID = workspaceID
        self.slotJobID = slotJobID
        self.id = id
        self.link = link
        self.hostID = hostID
        self.project = project
        self.sessions = sessions
        self.remotePort = remotePort
    }
}
