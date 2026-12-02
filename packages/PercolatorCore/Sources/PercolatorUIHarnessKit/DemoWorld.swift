import Foundation
import PercolatorProtocol

/// The demo world (#1182): the one definition of the website's demo (groups, projects, tints, sessions, turns, hosts,
/// build queue), checked in at `fixtures/demo-world.json`. The harness's `demo` scene seeds a real daemon from it
/// (`DemoScene`); the iOS `PercolatorDemo` reads the same file. `load` refuses a world with a `problem`.
public struct DemoWorld: Codable, Equatable, Sendable {
    public static let version = 1

    /// `fixtures/demo-world.json` in this checkout.
    public static let file = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "fixtures/demo-world.json")

    public var version: Int
    public var hosts: Hosts
    public var groups: [Group]
    public var goose: Goose
    public var terminal: Terminal
    public var slotJobs: [SlotJob]
    public var diff: Diff
    public var simulator: Simulator
    public var browser: Browser
    /// What each provider reports (#1213): its catalog, plan and usage; nil = nothing (the provider shows no bars).
    public var providers: Providers?

    public struct Hosts: Codable, Equatable, Sendable {
        /// This Mac's name in the world (the daemon's `host.name`).
        public var local: String
        /// Paired hosts shown in the host switcher (never connected).
        public var remotes: [String]
    }

    public struct Group: Codable, Equatable, Sendable {
        public var name: String
        public var projects: [Project]
    }

    public struct Project: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            /// The Goose Alarm fixture app, built for the scene's simulator.
            case iosApp
            /// A static page the harness serves on loopback for the browser tab.
            case webApp
        }

        public var name: String
        /// `#RRGGBB` (`appearance.tint`).
        public var tint: String
        public var kind: Kind?
        public var page: Page?
        /// The root session first (any name), then worktree sessions; a `parent` names an earlier one.
        public var sessions: [Session]
    }

    public struct Page: Codable, Equatable, Sendable {
        public var title: String
        public var question: String
        public var answers: [String]
    }

    public struct Session: Codable, Equatable, Sendable {
        public enum Workspace: String, Codable, Sendable { case root, worktree }

        public var name: String
        public var workspace: Workspace
        /// An agent-created child of this session (`session.spawn` from the parent's agent).
        public var parent: String?
        /// The turn ends while nobody looks: the session stays unread.
        public var unread: Bool?
        public var turn: Turn?

        /// A worktree session's branch: the title in kebab-case (`Raise the Honk Limit to 11` -> `raise-the-honk-limit-to-11`), as the namer derives it.
        public var branch: String {
            var slug = ""
            for character in name.lowercased() {
                if character.isASCII, character.isLetter || character.isNumber {
                    slug.append(character)
                } else if !slug.isEmpty, slug.last != "-" {
                    slug.append("-")
                }
            }
            while slug.last == "-" { slug.removeLast() }
            return slug
        }
    }

    /// One recorded turn the fake `claude` replays (`DemoTurns`). Exactly one shape: `steps` + `reply` (a tool run),
    /// `reply` alone, `approval` (waits on a Bash approval) or `question` (waits on an `AskUserQuestion`).
    public struct Turn: Codable, Equatable, Sendable {
        public var prompt: String
        public var steps: [Step]?
        public var reply: String?
        public var approval: Approval?
        public var question: Question?
    }

    public struct Step: Codable, Equatable, Sendable {
        public var tool: String
        public var input: JSONValue
        public var result: String
    }

    public struct Approval: Codable, Equatable, Sendable {
        public var command: String
        public var description: String
    }

    public struct Question: Codable, Equatable, Sendable {
        public var header: String
        public var question: String
        public var options: [Option]

        public struct Option: Codable, Equatable, Sendable {
            public var label: String
            public var description: String
        }
    }

    /// The Goose Alarm app's screens.
    public struct Goose: Codable, Equatable, Sendable {
        public var alarm: String
        public var honkLevel: Int
        public var maxHonk: Int
        public var snooze: String
        public var awake: String
    }

    public struct Terminal: Codable, Equatable, Sendable {
        public var session: String
        public var lines: [String]
    }

    public struct SlotJob: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case running, queued }

        public var label: String
        public var session: String
        public var state: State
        public var lines: [String]
    }

    /// The changed image in `session`'s diff: `image` drawn at `smallSize` on the base, `bigSize` uncommitted.
    public struct Diff: Codable, Equatable, Sendable {
        public var session: String
        public var image: String
        public var smallSize: Int
        public var bigSize: Int
    }

    public struct Simulator: Codable, Equatable, Sendable {
        public var session: String
        public var project: String
        public var bundleID: String
    }

    public struct Browser: Codable, Equatable, Sendable {
        public var session: String
    }

    public struct Providers: Codable, Equatable, Sendable {
        public var claude: Provider?
        public var codex: Provider?
    }

    /// One provider as its CLI reports itself: Claude through `initialize`, `get_usage` and every turn's
    /// `rate_limit_event`; Codex through `model/list`, `account/read` and `account/rateLimits/read` (`DemoProviders`).
    public struct Provider: Codable, Equatable, Sendable {
        /// The account's plan as the CLI words it (Claude `subscriptionType`, Codex `planType`).
        public var plan: String?
        /// The model id the turns run (Claude's init line); a catalog entry's value or `resolvedModel`, so the status
        /// bar shows its display name.
        public var model: String?
        public var models: [Model]
        public var usage: Usage?
    }

    /// A catalog entry, as `ModelInfo` holds it.
    public struct Model: Codable, Equatable, Sendable {
        public var value: String
        public var resolvedModel: String?
        public var displayName: String
        public var description: String?
        public var effortLevels: [String]?
    }

    /// The rate-limit windows the provider reports (the path real usage takes into the daemon).
    public struct Usage: Codable, Equatable, Sendable {
        public var fiveHour: Window
        public var sevenDay: Window

        /// `utilization` 0...1; the window resets `resetsInMinutes` after the scene is seeded.
        public struct Window: Codable, Equatable, Sendable {
            public var utilization: Double
            public var resetsInMinutes: Int
        }
    }

    /// Reads and checks `url`: a decode failure or a `problem` throws.
    public static func load(from url: URL = file) throws -> DemoWorld {
        let world = try JSONDecoder().decode(DemoWorld.self, from: Data(contentsOf: url))
        if let problem = world.problem { throw FixtureError.unexpectedResponse("demo world: \(problem)") }
        return world
    }

    // MARK: Lookups

    public var projects: [Project] { groups.flatMap(\.projects) }
    public var sessions: [Session] { projects.flatMap(\.sessions) }

    public func project(named name: String) -> Project? { projects.first { $0.name == name } }
    public func session(named name: String) -> Session? { sessions.first { $0.name == name } }
    /// The project holding the session `name`.
    public func project(ofSession name: String) -> Project? { projects.first { $0.sessions.contains { $0.name == name } } }

    // MARK: Checks

    /// Why the world can't be seeded, nil when it can. Names become folder names (no `/`, no leading `.`, 1-64
    /// characters); session names are unique across the world (every reference names one).
    public var problem: String? {
        guard version == Self.version else { return "version: \(Self.version)" }
        guard !hosts.local.isEmpty, hosts.remotes.allSatisfy({ !$0.isEmpty }) else { return "hosts: empty name" }
        guard !groups.isEmpty else { return "groups: at least one" }
        let projectNames = projects.map(\.name)
        guard Set(projectNames).count == projectNames.count else { return "projects: duplicate names" }
        let sessionNames = sessions.map(\.name)
        guard Set(sessionNames).count == sessionNames.count else { return "sessions: duplicate names" }
        let branches = sessions.map(\.branch)
        guard Set(branches).count == branches.count, !branches.contains("") else { return "sessions: names need distinct, non-empty branch slugs" }
        // The fake `claude` replays the first prompt found in the line: none may hold another.
        let prompts = sessions.compactMap(\.turn?.prompt)
        for (index, prompt) in prompts.enumerated()
        where prompts.enumerated().contains(where: { $0.offset != index && $0.element.contains(prompt) }) {
            return "prompt \"\(prompt)\": inside another prompt"
        }
        for group in groups {
            guard Self.nameProblem(group.name) == nil, !group.projects.isEmpty else { return "group \"\(group.name)\": name, projects" }
            for project in group.projects {
                if let problem = projectProblem(project) { return "project \"\(project.name)\": \(problem)" }
            }
        }
        return referencesProblem
    }

    private func projectProblem(_ project: Project) -> String? {
        if let reason = Self.nameProblem(project.name) { return reason }
        guard Self.isTint(project.tint) else { return "tint: #RRGGBB" }
        guard let root = project.sessions.first, root.workspace == .root, root.parent == nil else {
            return "first session: the root session"
        }
        guard project.sessions.dropFirst().allSatisfy({ $0.workspace == .worktree }) else { return "later sessions: worktrees" }
        guard (project.kind == .webApp) == (project.page != nil) else { return "page: exactly for a webApp" }
        if let page = project.page, page.title.isEmpty || page.question.isEmpty || page.answers.isEmpty {
            return "page: title, question, answers"
        }
        for (index, session) in project.sessions.enumerated() {
            if let reason = Self.nameProblem(session.name) { return "session \"\(session.name)\": \(reason)" }
            if let parent = session.parent {
                let earlier = project.sessions[..<index]
                guard let owner = earlier.first(where: { $0.name == parent }), owner.parent == nil, owner.turn != nil else {
                    return "session \"\(session.name)\": parent names an earlier top-level session with a turn"
                }
                guard session.turn != nil else { return "session \"\(session.name)\": a child needs its turn (its spawn prompt)" }
            }
            if let turn = session.turn, let problem = Self.turnProblem(turn) { return "session \"\(session.name)\": \(problem)" }
        }
        return nil
    }

    static func turnProblem(_ turn: Turn) -> String? {
        if let reason = promptProblem(turn.prompt) { return "prompt: \(reason)" }
        let shapes = [turn.steps != nil, turn.approval != nil, turn.question != nil].filter { $0 }.count
        guard shapes <= 1 else { return "turn: one of steps, approval, question" }
        let waits = turn.approval != nil || turn.question != nil
        if waits {
            guard turn.reply == nil else { return "turn: no reply while waiting" }
        } else {
            guard let reply = turn.reply, !reply.isEmpty else { return "turn: a reply" }
        }
        if let steps = turn.steps, steps.isEmpty || steps.contains(where: { $0.tool.isEmpty || $0.input.objectValue == nil }) {
            return "steps: a tool and an input object each"
        }
        if let approval = turn.approval, approval.command.isEmpty { return "approval: a command" }
        if let question = turn.question, question.question.isEmpty || !(2...4).contains(question.options.count) {
            return "question: text and 2-4 options"
        }
        return nil
    }

    /// The fake `claude` finds a prompt as a substring of the JSON line the daemon sends: only text JSON encodes as
    /// itself (no `"`, `\`, `/`, control characters), 1-200 characters.
    static func promptProblem(_ prompt: String) -> String? {
        guard (1...200).contains(prompt.count) else { return "1-200 characters" }
        let refused = CharacterSet(charactersIn: "\"\\/").union(.controlCharacters)
        guard prompt.unicodeScalars.allSatisfy({ !refused.contains($0) }) else { return "no quotes, slashes or control characters" }
        return nil
    }

    private var referencesProblem: String? {
        let names = Set(sessions.map(\.name))
        let named = [terminal.session, diff.session, simulator.session, browser.session] + slotJobs.map(\.session)
        if let missing = named.first(where: { !names.contains($0) }) { return "\"\(missing)\": no such session" }
        guard project(named: simulator.project)?.kind == .iosApp, project(ofSession: simulator.session)?.name == simulator.project else {
            return "simulator: an iosApp project and one of its sessions"
        }
        guard project(ofSession: browser.session)?.kind == .webApp else { return "browser: a webApp project's session" }
        guard slotJobs.allSatisfy({ (1...64).contains($0.label.count) && $0.lines.count <= FixtureSpec.SlotJob.maxLines }) else {
            return "slotJobs: labels 1-64 characters, at most \(FixtureSpec.SlotJob.maxLines) lines"
        }
        guard !diff.image.isEmpty, !diff.image.hasPrefix("/"), !diff.image.contains(".."),
              (8...1024).contains(diff.smallSize), (8...1024).contains(diff.bigSize), diff.smallSize != diff.bigSize else {
            return "diff: a relative image path, two sizes 8-1024"
        }
        guard (0...goose.maxHonk).contains(goose.honkLevel) else { return "goose: honkLevel within maxHonk" }
        for (name, provider) in [("claude", providers?.claude), ("codex", providers?.codex)] {
            if let provider, let problem = Self.providerProblem(provider) { return "providers.\(name): \(problem)" }
        }
        return nil
    }

    static func providerProblem(_ provider: Provider) -> String? {
        let values = provider.models.map(\.value)
        guard !values.isEmpty, Set(values).count == values.count,
              provider.models.allSatisfy({ !$0.value.isEmpty && !$0.displayName.isEmpty }) else {
            return "models: at least one, distinct non-empty values, display names"
        }
        if let model = provider.model, !provider.models.contains(where: { $0.value == model || $0.resolvedModel == model }) {
            return "model: a catalog entry's value or resolvedModel"
        }
        if let plan = provider.plan, plan.isEmpty { return "plan: not empty" }
        if let usage = provider.usage, ![usage.fiveHour, usage.sevenDay].allSatisfy({ (0...1).contains($0.utilization) && $0.resetsInMinutes > 0 }) {
            return "usage: utilization 0...1, resetsInMinutes above 0"
        }
        return nil
    }

    static func nameProblem(_ name: String) -> String? {
        guard (1...64).contains(name.count) else { return "1-64 characters" }
        guard !name.contains("/"), !name.hasPrefix("."), !name.hasPrefix("-") else { return "no /, not starting with . or -" }
        guard name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return "no control characters" }
        return nil
    }

    static func isTint(_ hex: String) -> Bool {
        hex.count == 7 && hex.hasPrefix("#") && hex.dropFirst().allSatisfy(\.isHexDigit)
    }
}
