import Foundation
import PercolatorProtocol

/// Where a panel runs: the session and checkout its tab is in. A `choices` run (#1569) from a project's Settings page has no
/// session, one from the host's page no project either (its working directory is then `checkout`, told to nobody). Goes to the program as `context` on stdin and as
/// `PERCOLATOR_*` environment variables. `sessions`, `tabs` (#1479) and `workItems` (#1649) are on stdin only, and only when the manifest's
/// `context` declares them.
struct PanelContext: Sendable, Equatable {
    var host: HostID
    var project: Project?
    var session: Session?
    var checkout: URL
    var branch: String?
    /// The project's sessions (`PanelContextField.sessions`); nil when not declared.
    var sessions: [Session]?
    /// `PanelContextField.tabs` is declared: the session's open tabs go in.
    var tabs = false
    /// The host's sessions on an issue (`PanelContextField.workItems`); nil when not declared.
    var workItems: [Session]?

    /// The project's `origin` remote, else its first.
    var repo: String? {
        let remotes = project?.remotes ?? []
        return (remotes.first { $0.name == "origin" } ?? remotes.first)?.url
    }

    var json: JSONValue {
        var object: [String: JSONValue] = ["host": .string(host.rawValue)]
        if let project {
            object["project"] = .object(["id": .string(project.id.description), "name": .string(project.name), "path": .string(project.path)])
            object["path"] = .string(checkout.path)
        }
        if let session { object["session"] = .object(["id": .string(session.id.description), "name": .string(session.name)]) }
        if let repo { object["repo"] = .string(repo) }
        if let branch { object["branch"] = .string(branch) }
        if let sessions, let project {
            let listed = PanelContextState.sessions(sessions, current: session?.id, in: project)
            object["sessions"] = .array(listed.entries)
            if listed.truncated { object["sessionsTruncated"] = .bool(true) }
        }
        if tabs, let session {
            let listed = PanelContextState.tabs(of: session)
            object["tabs"] = .array(listed.entries)
            if listed.truncated { object["tabsTruncated"] = .bool(true) }
        }
        if let workItems {
            let listed = PanelContextState.workItems(workItems)
            object["workItems"] = .array(listed.entries)
            if listed.truncated { object["workItemsTruncated"] = .bool(true) }
        }
        return .object(object)
    }

    func environment(panel: PanelDefinition) -> [String: String] {
        var environment = [
            "PERCOLATOR_HOST": host.rawValue,
            "PERCOLATOR_PANEL": panel.name,
            "PERCOLATOR_PANEL_DIR": panel.folder.path,
        ]
        if let project {
            environment["PERCOLATOR_PROJECT_ID"] = project.id.description
            environment["PERCOLATOR_PROJECT"] = project.name
            environment["PERCOLATOR_PROJECT_PATH"] = project.path
            environment["PERCOLATOR_PATH"] = checkout.path
        }
        if let session { environment["PERCOLATOR_SESSION_ID"] = session.id.description }
        if let repo { environment["PERCOLATOR_REPO"] = repo }
        if let branch { environment["PERCOLATOR_BRANCH"] = branch }
        return environment
    }
}

/// What a good run printed: its validated tree and the tail of its standard error.
struct PanelRunOutput: Sendable, Equatable {
    var tree: PanelTree
    var stderr: String?
}

/// What a good `choices` run printed (#1569), and the tail of its standard error.
struct PanelChoicesOutput: Sendable, Equatable {
    var options: [PanelOption]
    var stderr: String?
}

/// A run that printed no tree to show: kept as the view's `PanelRunError` over the last good tree.
struct PanelRunFailure: Error, Sendable, Equatable {
    var message: String
    var stderr: String?
    var exitCode: Int32?
}

/// Runs a panel's program once (ADR 0050): the event, the tab's state, the context and the props go in as one JSON
/// object on stdin, one view tree comes out on stdout, the process exits. The checkout is its working directory; the
/// daemon's environment plus `PanelContext.environment`. Killed (with its process group) after the manifest's
/// timeout or when the calling task is cancelled (a newer run superseded it). Stdout past `outputLimit` fails the run.
struct PanelRunner: Sendable {
    static let outputLimit = 1024 * 1024
    /// How much of standard error a failure keeps (its tail).
    static let stderrTail = 4 * 1024
    /// The most choices a `choices` run may list (#1569).
    static let maxChoices = 500

    let processes: ProcessRunner
    /// The daemon's environment for the program (`PATH` included).
    let environment: @Sendable () async -> [String: String]
    /// Where each panel gets a folder of its own to write (`PERCOLATOR_PANEL_CACHE`), so it never writes into its own
    /// folder (any change there reruns it, and changes a project panel's hash). Nil: none (tests).
    let cacheRoot: URL?
    /// Finds the JavaScript panel runner (`percolator-panels`, ADR 0053) a `run[0]` of `scriptRunnerName` means, at
    /// each such run (one stat), so a runner built after the daemon started is used. Nil: not there.
    let scriptRunner: (@Sendable () -> URL?)?

    /// The name `run[0]` uses for the script runner (`["percolator-panels", "panel.js"]`): never looked up on `PATH`.
    static let scriptRunnerName = "percolator-panels"

    init(
        processes: ProcessRunner = ProcessRunner(), cacheRoot: URL? = nil, scriptRunner: (@Sendable () -> URL?)? = nil,
        environment: @escaping @Sendable () async -> [String: String]
    ) {
        self.processes = processes
        self.cacheRoot = cacheRoot
        self.scriptRunner = scriptRunner
        self.environment = environment
    }

    /// `<cacheRoot>/host/<name>` for host and bundled panels, `<cacheRoot>/project-<project>/<name>` for a project's.
    func cache(for panel: PanelDefinition, project: Project?) -> URL? {
        guard let cacheRoot else { return nil }
        let scope = if panel.source == .project, let project { "project-\(project.id.local)" } else { "host" }
        return cacheRoot.appending(path: scope, directoryHint: .isDirectory).appending(path: panel.name, directoryHint: .isDirectory)
    }

    func run(
        _ panel: PanelDefinition, manifest: PanelManifest, event: JSONValue, state: [String: JSONValue]?, saved: [[String: JSONValue]] = [],
        props: [String: JSONValue]?, context: PanelContext
    ) async throws -> PanelRunOutput {
        let printed = try await output(of: panel, manifest: manifest, event: event, state: state, props: manifest.props(saved: saved, own: props), context: context)
        return PanelRunOutput(tree: try Self.tree(from: printed.stdout, manifest: manifest, stderr: printed.stderr), stderr: printed.stderr)
    }

    /// The choices of a prop (#1569): the same run with a `choices` event, whose program prints options instead of a tree.
    func choices(
        _ panel: PanelDefinition, manifest: PanelManifest, event: JSONValue, state: [String: JSONValue]? = nil, props: [String: JSONValue], context: PanelContext
    ) async throws -> PanelChoicesOutput {
        let printed = try await output(of: panel, manifest: manifest, event: event, state: state, props: props, context: context)
        return PanelChoicesOutput(options: try Self.options(from: printed.stdout, manifest: manifest, stderr: printed.stderr), stderr: printed.stderr)
    }

    /// How to fetch a picture (#1663): the same run with an `image` event, whose program prints an address and headers.
    func image(
        _ panel: PanelDefinition, manifest: PanelManifest, event: JSONValue, state: [String: JSONValue]?, props: [String: JSONValue], context: PanelContext
    ) async throws -> (answer: PanelImageAnswer, stderr: String?) {
        let printed = try await output(of: panel, manifest: manifest, event: event, state: state, props: props, context: context)
        do {
            return (try PanelImageAnswer(printed: printed.stdout, panelAPI: manifest.panelAPI), printed.stderr)
        } catch {
            throw PanelRunFailure(message: error.message, stderr: printed.stderr, exitCode: 0)
        }
    }

    /// One run of the program: its standard output, whole, and the tail of its standard error.
    private func output(
        of panel: PanelDefinition, manifest: PanelManifest, event: JSONValue, state: [String: JSONValue]?, props: [String: JSONValue], context: PanelContext
    ) async throws -> (stdout: Data, stderr: String?) {
        var input: [String: JSONValue] = ["event": event, "context": context.json]
        input["state"] = .object(state ?? [:])
        input["props"] = .object(props)
        let stdin = try JSONEncoder().encode(JSONValue.object(input))
        let runner = if let scriptRunner, manifest.run.first == Self.scriptRunnerName { await BlockingIO.runToCompletion(scriptRunner) } else { URL?.none }
        let (executable, arguments) = try Self.command(manifest.run, folder: panel.folder, scriptRunner: runner)
        var environment = await environment().merging(context.environment(panel: panel)) { _, panel in panel }
        if let cache = cache(for: panel, project: context.project) {
            let made = await BlockingIO.runToCompletion {
                (try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
            }
            if made { environment["PERCOLATOR_PANEL_CACHE"] = cache.path }
        }
        let captured: ProcessRunner.Captured
        do {
            captured = try await processes.capture(
                executable, arguments: arguments, currentDirectory: context.checkout, environment: environment, timeout: manifest.timeout,
                input: stdin, outputLimit: Self.outputLimit, errorLimit: 256 * 1024)
        } catch is CommandTimedOut {
            throw PanelRunFailure(message: "The panel didn't finish within \(Self.seconds(manifest.timeout))")
        } catch let failure as ProcessRunner.LaunchFailed {
            throw PanelRunFailure(message: "Couldn't run \(manifest.run[0]): \(failure.underlying.localizedDescription)")
        }
        let stderr = Self.tail(captured.stderr)
        guard captured.status == 0 else {
            throw PanelRunFailure(message: "The panel exited with status \(captured.status)", stderr: stderr, exitCode: captured.status)
        }
        guard !captured.stdoutTruncated else {
            throw PanelRunFailure(message: "The panel printed more than \(Self.outputLimit / 1024) KB", stderr: stderr)
        }
        return (captured.stdout, stderr)
    }

    /// The printed tree, validated: valid JSON, a known shape, the manifest's `panelAPI`, and no node, toolbar item,
    /// field or accessory this API doesn't define (the author's mistake shows now, not as a placeholder on each client).
    static func tree(from output: Data, manifest: PanelManifest, stderr: String?) throws(PanelRunFailure) -> PanelTree {
        let tree: PanelTree
        do {
            tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: output)
        } catch {
            let shown = output.isEmpty ? "The panel printed nothing" : "The panel didn't print a view tree: \(PanelTreeCheck.describe(error))"
            throw PanelRunFailure(message: shown, stderr: stderr, exitCode: 0)
        }
        guard tree.panelAPI == manifest.panelAPI else {
            throw PanelRunFailure(
                message: "The panel printed panelAPI \(tree.panelAPI) but panel.json declares \(manifest.panelAPI)", stderr: stderr, exitCode: 0)
        }
        if let unknown = PanelTreeCheck.firstUnknown(in: tree) {
            throw PanelRunFailure(message: "The view tree has a \(unknown) panelAPI \(tree.panelAPI) doesn't define", stderr: stderr, exitCode: 0)
        }
        if let repeated = PanelTreeCheck.firstRepeatedRow(in: tree.body) {
            throw PanelRunFailure(message: "The view tree has two rows with id \"\(repeated)\"", stderr: stderr, exitCode: 0)
        }
        if let repeated = PanelTreeCheck.firstRepeatedCard(in: tree.body) {
            throw PanelRunFailure(
                message: "The view tree has two cards with id \"\(repeated)\", and one has a detail", stderr: stderr, exitCode: 0)
        }
        if let repeated = PanelTreeCheck.firstRepeatedDetailId(in: tree.body) {
            throw PanelRunFailure(message: "The view tree has a detail with two \(repeated)", stderr: stderr, exitCode: 0)
        }
        if let problem = PanelTreeCheck.tableProblem(in: tree) {
            throw PanelRunFailure(message: problem, stderr: stderr, exitCode: 0)
        }
        return tree
    }

    /// The printed choices, validated: `{panelAPI, options: [{value, title, symbol}]}` with the manifest's `panelAPI`, at most
    /// `maxChoices`, each with a value of its own and a one-line title.
    static func options(from output: Data, manifest: PanelManifest, stderr: String?) throws(PanelRunFailure) -> [PanelOption] {
        func failure(_ message: String) -> PanelRunFailure { PanelRunFailure(message: message, stderr: stderr, exitCode: 0) }
        guard !output.isEmpty else { throw failure("The panel printed nothing") }
        guard let printed = try? JSONDecoder().decode(JSONValue.self, from: output), let items = printed["options"]?.arrayValue else {
            throw failure("The panel didn't print an object with options, a list of {value, title}")
        }
        guard printed["panelAPI"] == .number(Double(manifest.panelAPI)) else {
            throw failure("The panel's choices need panelAPI \(manifest.panelAPI), as panel.json declares")
        }
        guard items.count <= maxChoices else { throw failure("The panel printed \(items.count) options; at most \(maxChoices) are shown") }
        var options: [PanelOption] = []
        var values: Set<String> = []
        for (index, item) in items.enumerated() {
            guard let value = item["value"]?.stringValue, let title = item["title"]?.stringValue.flatMap(choiceTitle) else {
                throw failure("options[\(index)] isn't a {value, title} of text, with a title of one line and at most 200 characters")
            }
            guard values.insert(value).inserted else { throw failure("The panel printed two options with value \"\(value)\"") }
            options.append(PanelOption(value: value, title: title, symbol: item["symbol"]?.stringValue.flatMap { PanelManifest.clean($0, limit: 100) }))
        }
        return options
    }

    /// One line of at most 200 characters. Joined emoji and direction marks stay: titles are names from elsewhere.
    private static func choiceTitle(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let refused: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]
        guard !trimmed.isEmpty, trimmed.count <= 200, !trimmed.unicodeScalars.contains(where: { refused.contains($0.properties.generalCategory) })
        else { return nil }
        return trimmed
    }

    /// `run[0]`: `percolator-panels` is the bundled script runner; another bare name goes through `/usr/bin/env` (its
    /// `PATH` lookup); an absolute path runs as is; any other path is inside the panel's folder, never outside it (`../x`
    /// would run code a project panel's approval didn't cover). The other arguments are passed as written.
    static func command(_ run: [String], folder: URL, scriptRunner: URL? = nil) throws(PanelRunFailure) -> (URL, [String]) {
        let program = run[0]
        if program == scriptRunnerName {
            guard let scriptRunner else { throw PanelRunFailure(message: "The JavaScript panel runner (percolator-panels) isn't beside the daemon") }
            return (scriptRunner, Array(run.dropFirst()))
        }
        guard program.contains("/") else { return (URL(fileURLWithPath: "/usr/bin/env"), run) }
        if program.hasPrefix("/") { return (URL(fileURLWithPath: program), Array(run.dropFirst())) }
        // Lexical, never through the file system (`standardizedFileURL` treats a missing path differently).
        var parts: [Substring] = []
        for part in program.split(separator: "/") where part != "." {
            guard part == ".." else {
                parts.append(part)
                continue
            }
            guard parts.popLast() != nil else {
                throw PanelRunFailure(message: "panel.json's run names \(program), outside the panel's folder")
            }
        }
        guard !parts.isEmpty else { throw PanelRunFailure(message: "panel.json's run names \(program), which isn't a program") }
        return (folder.appending(path: parts.joined(separator: "/")), Array(run.dropFirst()))
    }

    private static func tail(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let text = String(decoding: data.suffix(stderrTail), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func seconds(_ duration: Duration) -> String {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return seconds == seconds.rounded() ? "\(Int(seconds)) s" : String(format: "%.1f s", seconds)
    }
}

/// Validation of a decoded tree against the API it names.
enum PanelTreeCheck {
    /// The first thing that decoded as a placeholder: `node "x"`, `toolbar item "x"`, `form field "x"`, `accessory "x"`,
    /// including the fields of a form a button opens (206, #1420).
    static func firstUnknown(in tree: PanelTree) -> String? {
        firstUnknown(in: tree.toolbar ?? [], of: "toolbar") ?? firstUnknown(in: tree.body)
    }

    private static func firstUnknown(in items: [PanelToolbarItem], of place: String) -> String? {
        for item in items {
            switch item {
            case .unknown(let kind, _): return "\(place) item \"\(kind)\""
            case .button(let button): if let found = firstUnknown(in: [button]) { return found }
            case .menu(let menu): if let found = firstUnknown(in: menu.items, of: "toolbar menu") { return found }
            default: break
            }
        }
        return nil
    }

    /// The first row id a list repeats (sections and nested rows alike: ids are unique across the list, #1436).
    static func firstRepeatedRow(in node: PanelNode) -> String? {
        guard let list = node.rowList else { return nil }
        var seen: Set<String> = []
        return list.allRows.first { !seen.insert($0.id).inserted }?.id
    }

    /// The first card id a board repeats where one of them has a detail (#1566): it goes by id. Without one a repeat draws.
    static func firstRepeatedCard(in node: PanelNode) -> String? {
        guard case .board(let board) = node else { return nil }
        let cards = board.columns.flatMap(\.cards)
        let detailed = Set(cards.filter { $0.detail != nil || $0.lazyDetail == true }.map(\.id))
        var seen: Set<String> = []
        return cards.first { !seen.insert($0.id).inserted && detailed.contains($0.id) }?.id
    }

    /// The first section id a detail repeats, or entry id a section repeats (#1661): `entries with id "x" in section "y"`.
    static func firstRepeatedDetailId(in node: PanelNode) -> String? {
        switch node {
        case .detail(let detail):
            let sections = detail.sections ?? []
            if let id = firstRepeated(sections.map(\.id)) { return "sections with id \"\(id)\"" }
            return sections.lazy.compactMap { section in
                firstRepeated(section.entries.map(\.id)).map { "entries with id \"\($0)\" in section \"\(section.id)\"" }
            }.first
        case .list(let list): return list.allRows.lazy.compactMap { $0.detail.flatMap(firstRepeatedDetailId(in:)) }.first
        case .table(let table): return firstRepeatedDetailId(in: .list(table.list))
        case .board(let board): return board.columns.lazy.flatMap(\.cards).compactMap { $0.detail.flatMap(firstRepeatedDetailId(in:)) }.first
        case .form, .grid, .empty, .loading, .error, .unknown: return nil
        }
    }

    /// What a table's columns get wrong (#1567): a repeated id, or an id a toolbar control has too (both are keys of the state).
    static func tableProblem(in tree: PanelTree) -> String? {
        guard case .table(let table) = tree.body else { return nil }
        if let id = firstRepeated(table.columns.map(\.id)) { return "The table has two columns with id \"\(id)\"" }
        let controls = tree.toolbarItems.compactMap(\.stateID)
        return controls.contains(table.id) ? "The table and a toolbar control both have the id \"\(table.id)\"" : nil
    }

    private static func firstRepeated(_ ids: [String]) -> String? {
        var seen: Set<String> = []
        return ids.first { !seen.insert($0).inserted }
    }

    static func firstUnknown(in node: PanelNode) -> String? {
        switch node {
        case .unknown(let kind, _):
            return "node \"\(kind)\""
        case .list(let list):
            for header in list.header ?? [] {
                if let found = firstUnknown(in: header) { return found }
            }
            for row in list.allRows {
                if let found = firstUnknown(in: row.accessories) ?? firstUnknown(in: row.actions) { return found }
                let cells = (row.cells ?? [:]).sorted { $0.key < $1.key }.map(\.value)
                if let found = firstUnknown(in: cells.compactMap(\.value)) ?? firstUnknown(in: cells.compactMap(\.action)) { return found }
                if let detail = row.detail, let found = firstUnknown(in: detail) { return found }
            }
            return nil
        case .table(let table):
            return firstUnknown(in: .list(table.list))
        case .form(let form):
            return firstUnknown(in: form)
        case .board(let board):
            for card in board.columns.flatMap(\.cards) {
                if let found = firstUnknown(in: card.accessories) ?? firstUnknown(in: card.actions) { return found }
                if let detail = card.detail, let found = firstUnknown(in: detail) { return found }
            }
            return nil
        case .grid(let grid):
            return grid.tiles.lazy.compactMap { firstUnknown(in: $0.actions) }.first
        case .detail(let detail):
            return firstUnknown(in: detail.actions)
        case .empty(let empty):
            return firstUnknown(in: empty.action.map { [$0] })
        case .loading, .error:
            return nil
        }
    }

    private static func firstUnknown(in form: PanelForm) -> String? {
        for field in form.fields {
            if case .unknown(let kind, _) = field { return "form field \"\(kind)\"" }
        }
        return nil
    }

    /// The forms buttons open.
    private static func firstUnknown(in actions: [PanelAction]?) -> String? {
        (actions ?? []).lazy.compactMap { $0.form.flatMap(firstUnknown(in:)) }.first
    }

    private static func firstUnknown(in accessories: [PanelAccessory]?) -> String? {
        for accessory in accessories ?? [] {
            if case .unknown(let kind, _) = accessory { return "accessory \"\(kind)\"" }
        }
        return nil
    }

    /// A decoding error in one line, with the path where it happened.
    static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return "not JSON" }
        let (context, what): (DecodingError.Context, String) = switch error {
        case .typeMismatch(_, let context): (context, "wrong type")
        case .valueNotFound(_, let context): (context, "missing value")
        case .keyNotFound(let key, let context): (context, "missing \"\(key.stringValue)\"")
        case .dataCorrupted(let context): (context, context.codingPath.isEmpty ? "not JSON" : "bad value")
        @unknown default: (DecodingError.Context(codingPath: [], debugDescription: ""), "bad value")
        }
        let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        return path.isEmpty ? what : "\(what) at \(path.hasPrefix(".") ? String(path.dropFirst()) : path)"
    }
}
