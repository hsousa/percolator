import Foundation
import PercolatorProtocol

/// The browser tools (#258): open and list the session's browser tabs (`workspace_close` closes one, #67); page tools in BrowserPageTools/BrowserNavigationTools (#318). Arguments are
/// checked here (a bad one never reaches the daemon); the daemon still validates addresses (http/https, local files) and tab
/// ownership, and its refusal comes back as the tool's error text.
public enum BrowserTools {
    public static let all: [ToolDefinition] = [makeOpen(clock: ContinuousClock()), list] + BrowserPageTools.all + BrowserNavigationTools.all

    /// Longest tab id accepted from an agent (ids the daemon mints are far shorter).
    static let maxTabIDLength = 200

    /// The `tab` argument every tab tool takes.
    static let tabProperty: JSONValue = .object(["type": .string("string"), "description": .string("The tab reference, as browser_open and browser_list show it (browser:<id>).")])

    /// `browser_open`; `clock` paces its load wait (#1164; tests pass a `ManualClock`).
    static func makeOpen(
        clock: any Clock<Duration>, timeout: Duration = BrowserNavigationTools.loadTimeout, interval: Duration = BrowserPageTools.pollInterval,
        deadline: Duration = BrowserNavigationTools.toolDeadline
    ) -> ToolDefinition {
        ToolDefinition(
            name: "browser_open",
            description: """
                Open a web page in a browser tab of this Percolator session, where the person can see it next to the \
                conversation. Give url (http or https, local and private-network addresses included; never open it in the \
                system browser unless they ask) or \
                path: a local HTML file (a mockup or page you wrote) opens rendered as a file:// page. Answers once the page \
                has loaded (up to 15 s). \
                In such a page ES modules and fetch() don't load: bundle or inline its scripts; relative CSS, scripts and \
                images beside it load. H.264, HEVC, AAC and HLS media don't play in this browser, and AAC sound can be missing \
                without an error: that is no bug in the page (check it in Safari or a simulator, or use AV1/VP9 with Opus). \
                Reuses the session's tab already showing that address; a new tab joins the session's \
                other browser tabs where the person put them. To show a change to a page you opened, browser_reload its tab \
                instead of opening a new address and closing the old tab. Shows the tab to the person (reveal) unless reveal \
                is false; close it with workspace_close.
                """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("The http or https address to open. Leave it out with path.")]),
                    "path": .object([
                        "type": .string("string"),
                        "description": .string("A local file to open as a page instead of url: absolute, ~/…, or relative to the workspace."),
                    ]),
                    "region": .object([
                        "type": .string("string"),
                        "enum": .array(LayoutRegion.allCases.map { .string($0.rawValue) }),
                        "description": .string("""
                            Leave it out unless the person asked for a place: side (beside the conversation, the default), main \
                            (replaces the conversation in view) or bottom. Only for the first browser tab: a new one joins the open \
                            ones (workspace_move moves it after). An open tab on this address stays where it is.
                            """),
                    ]),
                    "reveal": WorkspaceTools.revealProperty,
                ]),
                "additionalProperties": .bool(false),
            ])
        ) { arguments, context in
            try await open(arguments, context: context, clock: clock, timeout: timeout, interval: interval, deadline: deadline)
        }
    }

    /// The whole `browser_open` call, inside `deadline` from its start on `clock` (#1164: under the MCP client's 60 s; a slow
    /// load-wait read is cancelled at the deadline).
    static func open<C: Clock<Duration>>(
        _ arguments: JSONValue, context: any ToolContext, clock: C, timeout: Duration, interval: Duration, deadline: Duration
    ) async throws -> ToolResult {
        let limit = clock.now.advanced(by: deadline)
        guard arguments.objectValue != nil else { throw ToolError("Arguments must be an object with url or path") }
        let given = { (name: String) in arguments[name].map { $0 != .null } ?? false }
        var url = ""
        var path: String?
        switch (given("url"), given("path")) {
        case (true, true):
            throw ToolError("Give url or path, not both")
        case (false, false):
            throw ToolError("url (an http or https address) or path (a local file) is required")
        case (true, false):
            url = try string("url", in: arguments)
            guard !url.allSatisfy(\.isWhitespace) else { throw ToolError("url must be an http or https address") }
        case (false, true):
            let value = try string("path", in: arguments)
            guard !value.isEmpty, value.utf8.count <= WorkspaceTools.maxPathBytes,
                  !value.contains(where: { $0 == "\0" || $0.isNewline }) else {
                throw ToolError("path must be one line of at most \(WorkspaceTools.maxPathBytes) bytes")
            }
            path = value
        }
        var region: LayoutRegion?
        if let value = arguments["region"], value != .null {
            guard let raw = value.stringValue, let parsed = LayoutRegion(rawValue: raw) else {
                throw ToolError("region must be one of: \(LayoutRegion.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            region = parsed
        }
        var reveal = true
        if let value = arguments["reveal"], value != .null {
            guard let parsed = value.boolValue else { throw ToolError("reveal must be true or false") }
            reveal = parsed
        }
        // #666: while the session shows browser tabs, a new one joins them where the person put them, whatever is named.
        // Best effort: without the session (archived, another session's token) the daemon's refusal is the answer.
        if let session = try? await context.session() {
            region = session.effectiveLayout.region(forAgentOpening: .browser(BrowserTabID(host: session.id.host, local: "")), named: region)
        }
        let tab = try await context.openBrowser(url: url, path: path, region: region)
        let note = reveal ? await WorkspaceTools.revealNote(.browser(tab.id), context: context) : ""
        let opened = "Opened \(WorkspaceTab.reference(.browser(tab.id))) \(tab.url)\(note)"
        return ToolResult(text: await loaded(opened, tab: tab.id, context: context, clock: clock, timeout: timeout, interval: interval, limit: limit))
    }

    /// #1164: a capture straight after the open raced the load. Waits until the page reads, is complete and is past the blank
    /// page a new tab starts on; a reused tab already showing it answers at once (`fresh` is not asked). At most `timeout`, and
    /// never past `limit`: a watcher cancels a read still held then. Never fails the open: a page still loading or a refused
    /// read is a line saying to wait with `browser_wait_for`.
    static func loaded<C: Clock<Duration>>(
        _ opened: String, tab: BrowserTabID, context: any ToolContext, clock: C, timeout: Duration, interval: Duration, limit: C.Instant
    ) async -> String {
        let advice = "browser_wait_for with load before reading or capturing it."
        let stopped = "\(opened)\nStopped waiting for it to load: \(advice)"
        let left = clock.now.duration(to: limit)
        guard left > .zero else { return stopped }
        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    var page: JSONValue?
                    _ = try await BrowserPageTools.poll(clock: clock, timeout: min(timeout, left), interval: interval) {
                        guard let state = try await BrowserPage.state(context, tab: tab), state["ready"]?.stringValue == "complete",
                              let url = state["url"]?.stringValue, url != "about:blank" else { return false }
                        page = state
                        return true
                    }
                    if let page { return BrowserPage.loadedText(opened, page) }
                    if left < timeout { return stopped }
                    return "\(opened)\nIt hasn't finished loading after \(timeout.components.seconds) s: \(advice)"
                }
                group.addTask {
                    try await clock.sleep(for: left)
                    return stopped
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                return first
            }
        } catch is CancellationError {
            return opened
        } catch {
            return "\(opened)\nCouldn't wait for it to load (\(ToolResult.failure(error).text)): \(advice)"
        }
    }

    static let list = ToolDefinition(
        name: "browser_list",
        description: """
            List this Percolator session's browser tabs, one per line: tab reference (browser:<id>), address, [agent] when \
            you are driving it (a person who takes a tab over clears it), [held by the \
            person] when they keep it (read it, but don't act on it until they hand it back), title.
            """,
        inputSchema: .object([
            "type": .string("object"), "properties": .object([:]), "additionalProperties": .bool(false),
        ])
    ) { _, context in
        let tabs = try await context.browserTabs()
        guard !tabs.isEmpty else { return ToolResult(text: "No browser tabs are open in this session.") }
        return ToolResult(text: tabs.map(line(for:)).joined(separator: "\n"))
    }

    /// A required string argument.
    static func string(_ name: String, in arguments: JSONValue) throws -> String {
        guard arguments.objectValue != nil else { throw ToolError("Arguments must be an object with \(name)") }
        guard let value = arguments[name]?.stringValue else { throw ToolError("\(name) is required and must be a string") }
        return value
    }

    /// A tab named by its reference (`browser:<id>`, as browser_open/browser_list/workspace_layout print it), the
    /// host-qualified `browser:<host>:<id>`, or the bare wire id (`host:id`) older answers printed: printable ASCII
    /// letters, digits, `-`, `_`, `.`, `:`; anything else (whitespace, control characters, a runaway length) is refused
    /// before it is sent anywhere. The short form takes the session's host. A tab the session's tab cache doesn't hold (closed,
    /// moved away) is refused with advice before anything is sent (#1164: the daemon's generic denial left the agent guessing);
    /// one the cache still holds but the daemon refuses keeps the daemon's answer.
    static func tabID(_ raw: String, context: any ToolContext) async throws -> BrowserTabID {
        let id = try await parsedTabID(raw, context: context)
        guard try await context.browserTabs().contains(where: { $0.id == id }) else {
            throw ToolError(
                "\(WorkspaceTab.reference(.browser(id))) isn't open in this session anymore (closed?): browser_list lists the open tabs, or browser_open it again.")
        }
        return id
    }

    private static func parsedTabID(_ raw: String, context: any ToolContext) async throws -> BrowserTabID {
        let allowed = raw.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: ":")
        }
        let refused = ToolError("tab must be a browser tab reference from browser_list (browser:<id>)")
        guard raw.utf8.count <= maxTabIDLength, allowed else { throw refused }
        let prefix = "browser:"
        guard raw.hasPrefix(prefix) else {
            guard let id = BrowserTabID(string: raw) else { throw refused }
            return id
        }
        let rest = String(raw.dropFirst(prefix.count))
        guard !rest.isEmpty else { throw refused }
        if rest.contains(":") {
            guard let id = BrowserTabID(string: rest) else { throw refused }
            return id
        }
        return BrowserTabID(host: try await context.session().id.host, local: rest)
    }

    /// `browser:<id> <url> [agent] <title>`; a blank tab shows `about:blank`; `[agent]` while the agent drives it
    /// (#318); `[held by the person]` while they hold it (#1680); the title on one line.
    static func line(for tab: BrowserTab) -> String {
        var parts = [WorkspaceTab.reference(.browser(tab.id)), tab.url.isEmpty ? "about:blank" : tab.url]
        if tab.agentActive == true { parts.append("[agent]") }
        if tab.held == true { parts.append("[held by the person]") }
        if let title = tab.title?.split(whereSeparator: \.isNewline).joined(separator: " "), !title.isEmpty {
            parts.append(title)
        }
        return parts.joined(separator: " ")
    }
}
