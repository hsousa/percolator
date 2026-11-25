import Foundation
import PercolatorProtocol

/// The browser tools (#258): open and list the session's browser tabs (`workspace_close` closes one, #67); page tools in BrowserPageTools/BrowserNavigationTools (#318). Arguments are
/// checked here (a bad one never reaches the daemon); the daemon still validates addresses (http/https, local files) and tab
/// ownership, and its refusal comes back as the tool's error text.
public enum BrowserTools {
    public static let all: [ToolDefinition] = [open, list] + BrowserPageTools.all + BrowserNavigationTools.all

    /// Longest tab id accepted from an agent (ids the daemon mints are far shorter).
    static let maxTabIDLength = 200

    /// The `tab` argument every tab tool takes.
    static let tabProperty: JSONValue = .object(["type": .string("string"), "description": .string("The tab reference, as browser_open and browser_list show it (browser:<id>).")])

    static let open = ToolDefinition(
        name: "browser_open",
        description: """
            Open a web page in a browser tab of this Percolator session, where the person can see it next to the \
            conversation. Give url (http or https, local and private-network addresses included: some sites need the person's \
            answer in Percolator first, private ones until approved; never open it in the system browser unless they ask) or path: a local HTML file (a mockup or page you wrote) opens rendered as a file:// page. \
            In such a page ES modules and fetch() don't load: bundle or inline its scripts; relative CSS, scripts and \
            images beside it load. Reuses the session's tab already showing that address; a new tab joins the session's \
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
        return ToolResult(text: "Opened \(WorkspaceTab.reference(.browser(tab.id))) \(tab.url)\(note)")
    }

    static let list = ToolDefinition(
        name: "browser_list",
        description: """
            List this Percolator session's browser tabs, one per line: tab reference (browser:<id>), address, [agent] when \
            you are driving it (a person who takes a tab over clears it), title.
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
    /// before it is sent anywhere. The short form takes the session's host.
    static func tabID(_ raw: String, context: any ToolContext) async throws -> BrowserTabID {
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
    /// (#318); the title on one line.
    static func line(for tab: BrowserTab) -> String {
        var parts = [WorkspaceTab.reference(.browser(tab.id)), tab.url.isEmpty ? "about:blank" : tab.url]
        if tab.agentActive == true { parts.append("[agent]") }
        if let title = tab.title?.split(whereSeparator: \.isNewline).joined(separator: " "), !title.isEmpty {
            parts.append(title)
        }
        return parts.joined(separator: " ")
    }
}
