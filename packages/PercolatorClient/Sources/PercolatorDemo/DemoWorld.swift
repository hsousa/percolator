import Foundation
import PercolatorProtocol

/// The shared demo world (#1182, #1183), as far as the iOS demo shows it: groups, projects, tints, sessions with their
/// turns, the terminal, the providers' catalogs, plans and usage (#1213). The file is `fixtures/demo-world.json` (Core's `DemoWorld` checks it); this target bundles a byte
/// copy (`Resources/demo-world.json`). Keys this reader doesn't know (hosts, build queue, diff, simulator, browser) are
/// the Mac scene's and ignored.
struct DemoWorld: Decodable, Equatable, Sendable {
    var version: Int
    var groups: [Group]
    var terminal: Terminal
    var providers: Providers?

    struct Group: Decodable, Equatable, Sendable {
        var name: String
        var projects: [Project]
    }

    struct Project: Decodable, Equatable, Sendable {
        var name: String
        var tint: String
        /// The root session first (any name), then worktree sessions.
        var sessions: [Session]
    }

    struct Session: Decodable, Equatable, Sendable {
        enum Workspace: String, Decodable, Sendable { case root, worktree }

        var name: String
        var workspace: Workspace
        var parent: String?
        var unread: Bool?
        var turn: Turn?
    }

    /// One of: `steps` (+ `reply`), `reply` alone, `approval`, `question`.
    struct Turn: Decodable, Equatable, Sendable {
        var prompt: String
        var steps: [Step]?
        var reply: String?
        var approval: Approval?
        var question: Question?
    }

    struct Step: Decodable, Equatable, Sendable {
        var tool: String
        var input: JSONValue
        var result: String
    }

    struct Approval: Decodable, Equatable, Sendable {
        var command: String
        var description: String
    }

    struct Question: Decodable, Equatable, Sendable {
        var header: String
        var question: String
        var options: [Option]

        struct Option: Decodable, Equatable, Sendable {
            var label: String
            var description: String
        }
    }

    struct Terminal: Decodable, Equatable, Sendable {
        var session: String
        var lines: [String]
    }

    struct Providers: Decodable, Equatable, Sendable {
        var claude: Provider?
        var codex: Provider?
    }

    /// Core's `DemoWorld.Provider`: `model` is what the turns run, a catalog entry's value or `resolvedModel`.
    struct Provider: Decodable, Equatable, Sendable {
        var plan: String?
        var model: String?
        var models: [Model]
        var usage: Usage?
    }

    struct Model: Decodable, Equatable, Sendable {
        var value: String
        var resolvedModel: String?
        var displayName: String
        var description: String?
        var effortLevels: [String]?
    }

    struct Usage: Decodable, Equatable, Sendable {
        var fiveHour: Window
        var sevenDay: Window

        /// `utilization` 0...1; the window resets `resetsInMinutes` after the demo starts.
        struct Window: Decodable, Equatable, Sendable {
            var utilization: Double
            var resetsInMinutes: Int
        }
    }

    var projects: [Project] { groups.flatMap(\.projects) }

    /// The bundled copy.
    static let bundledFile = Bundle.module.url(forResource: "demo-world", withExtension: "json")

    static func load(from url: URL) throws -> DemoWorld {
        try JSONDecoder().decode(DemoWorld.self, from: Data(contentsOf: url))
    }

    /// The bundled world. A copy that can't be read is a build mistake `DemoWorldTests` catches, never a runtime state.
    static let bundled: DemoWorld = {
        guard let url = bundledFile, let world = try? load(from: url) else { preconditionFailure("demo-world.json missing or unreadable") }
        return world
    }()
}
