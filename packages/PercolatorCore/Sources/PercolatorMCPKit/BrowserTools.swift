import Foundation
import PercolatorProtocol

/// The browser tools (#258): open, list and close the session's browser tabs. No page automation. Arguments are
/// checked here (a bad one never reaches the daemon); the daemon still validates addresses (http/https only) and tab
/// ownership, and its refusal comes back as the tool's error text.
public enum BrowserTools {
    public static let all: [ToolDefinition] = [open, list, close]

    /// Longest tab id accepted from an agent (ids the daemon mints are far shorter).
    static let maxTabIDLength = 200

    static let open = ToolDefinition(
        name: "browser_open",
        description: """
            Open a web page in a browser tab of this Percolator session, where the person can see it next to the \
            conversation. Reuses the session's tab already showing that address. Only http and https addresses.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "url": .object(["type": .string("string"), "description": .string("The http or https address to open.")]),
                "region": .object([
                    "type": .string("string"),
                    "enum": .array(LayoutRegion.allCases.map { .string($0.rawValue) }),
                    "description": .string("Where the tab goes: main (next to the conversation), bottom, or side (the default)."),
                ]),
            ]),
            "required": .array([.string("url")]),
            "additionalProperties": .bool(false),
        ])
    ) { arguments, context in
        let url = try string("url", in: arguments)
        guard !url.allSatisfy(\.isWhitespace) else { throw ToolError("url must be an http or https address") }
        var region: LayoutRegion?
        if let value = arguments["region"], value != .null {
            guard let raw = value.stringValue, let parsed = LayoutRegion(rawValue: raw) else {
                throw ToolError("region must be one of: \(LayoutRegion.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            region = parsed
        }
        let tab = try await context.openBrowser(url: url, region: region)
        return ToolResult(text: "Opened \(tab.id) \(tab.url)")
    }

    static let list = ToolDefinition(
        name: "browser_list",
        description: "List this Percolator session's browser tabs, one per line: tab id, address, title.",
        inputSchema: .object([
            "type": .string("object"), "properties": .object([:]), "additionalProperties": .bool(false),
        ])
    ) { _, context in
        let tabs = try await context.browserTabs()
        guard !tabs.isEmpty else { return ToolResult(text: "No browser tabs are open in this session.") }
        return ToolResult(text: tabs.map(line(for:)).joined(separator: "\n"))
    }

    static let close = ToolDefinition(
        name: "browser_close",
        description: "Close one of this Percolator session's browser tabs, by the id browser_open or browser_list gave.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "tab": .object(["type": .string("string"), "description": .string("The tab id, as browser_list shows it.")]),
            ]),
            "required": .array([.string("tab")]),
            "additionalProperties": .bool(false),
        ])
    ) { arguments, context in
        let id = try tabID(try string("tab", in: arguments))
        try await context.closeBrowser(tab: id)
        return ToolResult(text: "Closed \(id)")
    }

    /// A required string argument.
    static func string(_ name: String, in arguments: JSONValue) throws -> String {
        guard arguments.objectValue != nil else { throw ToolError("Arguments must be an object with \(name)") }
        guard let value = arguments[name]?.stringValue else { throw ToolError("\(name) is required and must be a string") }
        return value
    }

    /// A tab id as the daemon writes it (`host:local`): printable ASCII letters, digits, `-`, `_`, `.`, one or more
    /// `:`; anything else (whitespace, control characters, a runaway length) is refused before it is sent anywhere.
    static func tabID(_ raw: String) throws -> BrowserTabID {
        let allowed = raw.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: ":")
        }
        guard raw.utf8.count <= maxTabIDLength, allowed, let id = BrowserTabID(string: raw) else {
            throw ToolError("tab must be a browser tab id from browser_list (host:id)")
        }
        return id
    }

    /// `<id> <url> <title>`; a blank tab shows `about:blank`; the title on one line.
    static func line(for tab: BrowserTab) -> String {
        var parts = ["\(tab.id)", tab.url.isEmpty ? "about:blank" : tab.url]
        if let title = tab.title?.split(whereSeparator: \.isNewline).joined(separator: " "), !title.isEmpty {
            parts.append(title)
        }
        return parts.joined(separator: " ")
    }
}
