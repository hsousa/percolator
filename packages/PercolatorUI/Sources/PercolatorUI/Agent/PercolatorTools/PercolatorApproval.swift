import Foundation
import PercolatorProtocol

/// What Claude's permission request for one of percolator's own MCP tools says (#950). nil (another tool, or input the
/// card can't read) keeps the raw card. Allow covers the whole input, so `body` shows every argument.
struct PercolatorApproval {
    let tool: PercolatorTool
    private let input: [String: JSONValue]

    init?(_ request: PermissionRequest) {
        // Claude's shape only: Codex never asks to approve an MCP call.
        guard request.toolName.hasPrefix(PercolatorTool.claudePrefix),
              let tool = PercolatorTool(rawValue: String(request.toolName.dropFirst(PercolatorTool.claudePrefix.count))),
              let input = request.input.objectValue, Self.reads(input, as: Self.fields(of: tool))
        else { return nil }
        (self.tool, self.input) = (tool, input)
    }

    var name: String { words.name }

    var question: String {
        if tool == .diskPrune, input["dry_run"]?.boolValue == true {
            return String(localized: "Allow disposable files to be listed?", bundle: #bundle)
        }
        return words.question
    }

    /// One line of `body`, drawn in parts: a value that wraps stays beside its label (or indented), so model text never
    /// starts a line where a label would.
    struct Line: Equatable {
        var depth = 0
        var label: String?
        var value: String

        var text: String {
            let line = label.map { value.isEmpty ? "\($0):" : "\($0): \(value)" } ?? value
            return String(repeating: "  ", count: depth) + line
        }
    }

    /// One line per short argument, then the ones this build doesn't know under their own keys, then the free text, each
    /// under its label and indented.
    var lines: [Line] {
        let lines = Self.lines(input, fields: Self.fields(of: tool))
        return lines.isEmpty ? [Line(value: String(localized: "No arguments", bundle: #bundle))] : lines
    }

    var body: String { lines.map(\.text).joined(separator: "\n") }

    // MARK: Arguments

    private struct Field {
        enum Kind {
            /// One line.
            case string, bool, number, strings
            /// Free text, on its own lines.
            case text
            /// `session_plan`'s sessions.
            case sessions
            /// `simulator_run`'s steps: one line each, the action then every other key (#1368).
            case steps
            /// `project_settings`' set (#1382): one line per config key and its value.
            case settings
            /// A JSON object on one line (panel props, event, state; #1426).
            case object
        }

        let key: String
        let label: String
        let kind: Kind

        init(_ key: String, _ label: String, _ kind: Kind = .string) {
            (self.key, self.label, self.kind) = (key, label, kind)
        }
    }

    private static func reads(_ input: [String: JSONValue], as fields: [Field]) -> Bool {
        fields.allSatisfy { field in
            guard let value = input[field.key], value != .null else { return true }
            switch field.kind {
            case .string, .text: return value.stringValue != nil
            case .bool: return value.boolValue != nil
            case .number: return value.doubleValue != nil
            case .strings: return value.arrayValue?.allSatisfy { $0.stringValue != nil } == true
            case .sessions:
                return value.arrayValue?.allSatisfy { item in
                    item.objectValue.map { reads($0, as: sessionFields) } == true
                } == true
            case .steps:
                return value.arrayValue?.allSatisfy { $0.objectValue?["action"]?.stringValue != nil } == true
            case .settings, .object: return value.objectValue != nil
            }
        }
    }

    private static func lines(_ input: [String: JSONValue], fields: [Field], depth: Int = 0) -> [Line] {
        let present = fields.compactMap { field in input[field.key].flatMap { $0 == .null ? nil : (field, $0) } }
        var lines = present.filter { $0.0.kind != .text }.flatMap { field, value -> [Line] in
            switch field.kind {
            case .sessions:
                return (value.arrayValue ?? []).enumerated().flatMap { index, item in
                    [Line(depth: depth, label: String(localized: "Session \(index + 1)", bundle: #bundle), value: "")]
                        + Self.lines(item.objectValue ?? [:], fields: sessionFields, depth: depth + 1)
                }
            case .steps:
                return (value.arrayValue ?? []).enumerated().map { index, item in
                    let step = item.objectValue ?? [:]
                    let rest = step.filter { $0.key != "action" && $0.value != .null }.sorted { $0.key < $1.key }
                        .map { "\($0.key): \(shown($0.value))" }
                    let text = ([step["action"]?.stringValue ?? ""] + (rest.isEmpty ? [] : [rest.joined(separator: ", ")])).joined(separator: " — ")
                    return Line(depth: depth, label: String(localized: "Step \(index + 1)", bundle: #bundle), value: flat(text))
                }
            case .settings:
                // A null value unsets the key (the tool reads it so).
                return (value.objectValue ?? [:]).sorted { $0.key < $1.key }.map {
                    Line(depth: depth, label: flat($0.key),
                         value: $0.value == .null ? String(localized: "unset", bundle: #bundle) : flat(shown($0.value)))
                }
            case .strings:
                let joined = (value.arrayValue ?? []).compactMap(\.stringValue).joined(separator: ", ")
                return [Line(depth: depth, label: field.label, value: flat(joined))]
            case .string, .bool, .number, .text, .object:
                return [Line(depth: depth, label: field.label, value: flat(shown(value)))]
            }
        }
        let known = Set(fields.map(\.key))
        lines += input.filter { !known.contains($0.key) && $0.value != .null }.sorted { $0.key < $1.key }
            .map { Line(depth: depth, label: flat($0.key), value: flat(shown($0.value))) }
        for (field, value) in present where field.kind == .text {
            lines.append(Line(depth: depth, label: field.label, value: ""))
            lines += (value.stringValue ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { Line(depth: depth + 1, value: flat(String($0), keepingTabs: true)) }
        }
        return lines
    }

    private static func shown(_ value: JSONValue) -> String {
        switch value {
        case .string(let string): return string
        case .bool(let flag):
            return flag ? String(localized: "yes", bundle: #bundle) : String(localized: "no", bundle: #bundle)
        case .number(let number):
            return Int(exactly: number).map(String.init) ?? String(number)
        default:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }

    /// Control characters, line breaks and bidirectional overrides become spaces: none may start a line or reorder one.
    /// Other characters that draw nothing show as escapes, so Allow never covers hidden text; only the joiners inside an
    /// emoji stay.
    private static func flat(_ value: String, keepingTabs: Bool = false) -> String {
        var flat = String.UnicodeScalarView()
        for character in value {
            let scalars = character.unicodeScalars
            let isEmoji = scalars.first.map { $0.properties.isEmoji && !$0.isASCII } == true
            var previous: Unicode.Scalar?
            for scalar in scalars {
                let category = scalar.properties.generalCategory
                // Two joiners in a row join nothing: they could spell a message.
                let joins = scalar == "\u{200D}" && previous != "\u{200D}"
                    || scalar == "\u{FE0F}" && previous != "\u{200D}" && previous != "\u{FE0F}"
                if keepingTabs && scalar == "\t" {
                    flat.append(scalar)
                } else if category == .control || category == .lineSeparator || category == .paragraphSeparator
                    || scalar.properties.isBidiControl {
                    flat.append(" ")
                } else if category == .format || scalar.properties.isDefaultIgnorableCodePoint, !(isEmoji && joins) {
                    flat.append(contentsOf: "\\u{\(String(scalar.value, radix: 16, uppercase: true))}".unicodeScalars)
                } else {
                    flat.append(scalar)
                }
                previous = scalar
            }
        }
        return String(flat)
    }

    private static var sessionFields: [Field] {
        [
            Field("title", String(localized: "Title", bundle: #bundle)),
            Field("purpose", String(localized: "Purpose", bundle: #bundle)),
            Field("project", String(localized: "Project", bundle: #bundle)),
            Field("provider", String(localized: "Provider", bundle: #bundle)),
            Field("model", String(localized: "Model", bundle: #bundle)),
            Field("project_root", String(localized: "Project root", bundle: #bundle), .bool),
            Field("agent", String(localized: "Agent in this session", bundle: #bundle), .bool),
        ]
    }

    private static var projectRequestFields: [Field] {
        [
            Field("action", String(localized: "Action", bundle: #bundle)), Field("folder", String(localized: "Folder", bundle: #bundle)),
            Field("url", String(localized: "Repository", bundle: #bundle)), Field("name", String(localized: "Name", bundle: #bundle)),
            Field("space", String(localized: "Space", bundle: #bundle)), Field("location", String(localized: "Location", bundle: #bundle)),
            Field("reason", String(localized: "Reason", bundle: #bundle), .text),
        ]
    }

    private static func fields(of tool: PercolatorTool) -> [Field] {
        let tab = Field("tab", String(localized: "Tab", bundle: #bundle))
        let ref = Field("ref", String(localized: "Element", bundle: #bundle))
        let url = Field("url", String(localized: "Address", bundle: #bundle))
        let path = Field("path", String(localized: "File", bundle: #bundle))
        let region = Field("region", String(localized: "Region", bundle: #bundle))
        let reveal = Field("reveal", String(localized: "Show the tab", bundle: #bundle), .bool)
        let udid = Field("udid", String(localized: "Simulator", bundle: #bundle))
        let session = Field("session", String(localized: "Session", bundle: #bundle))
        let agent = Field("agent", String(localized: "Agent", bundle: #bundle))
        let text = Field("text", String(localized: "Text", bundle: #bundle), .text)
        func number(_ key: String, _ label: String) -> Field { Field(key, label, .number) }
        return switch tool {
        case .browserOpen: [url, path, region, reveal]
        case .browserList, .simulatorList, .workspaceLayout, .sessionList, .diskUsage, .editorSelection, .panelList,
             .mergeQueueStatus, .mergeQueueRemove, .projectSetupTest: []
        case .browserSnapshot, .browserBack, .browserForward, .browserReload: [tab]
        case .browserScreenshot: [tab, Field("full_page", String(localized: "Whole page", bundle: #bundle), .bool)]
        case .browserClick: [tab, ref]
        case .browserType: [tab, ref, Field("submit", String(localized: "Press Return after", bundle: #bundle), .bool), text]
        case .browserPressKey: [tab, Field("key", String(localized: "Key", bundle: #bundle))]
        case .browserScroll:
            [tab, ref, number("dx", String(localized: "Horizontal", bundle: #bundle)),
             number("dy", String(localized: "Vertical", bundle: #bundle))]
        case .browserWaitFor:
            [tab, ref, Field("load", String(localized: "Page load", bundle: #bundle), .bool),
             number("timeoutMs", String(localized: "Timeout (ms)", bundle: #bundle)), text]
        case .browserNavigate: [tab, url]
        case .simulatorOpen:
            [udid, Field("type", String(localized: "Device type", bundle: #bundle)), reveal,
             Field("new_tab", String(localized: "In a new tab", bundle: #bundle), .bool)]
        case .simulatorClose, .simulatorScreenshot, .simulatorUITree: [udid]
        case .simulatorRun:
            [Field("steps", String(localized: "Steps", bundle: #bundle), .steps),
             Field("screenshot", String(localized: "Screenshot at the end", bundle: #bundle), .bool), udid]
        case .simulatorTap:
            [number("x", String(localized: "X", bundle: #bundle)), number("y", String(localized: "Y", bundle: #bundle)), udid]
        case .simulatorSwipe:
            [number("x1", String(localized: "From X", bundle: #bundle)), number("y1", String(localized: "From Y", bundle: #bundle)),
             number("x2", String(localized: "To X", bundle: #bundle)), number("y2", String(localized: "To Y", bundle: #bundle)),
             number("durationMs", String(localized: "Duration (ms)", bundle: #bundle)), udid]
        case .simulatorType: [udid, Field("keys", String(localized: "Keys after the text", bundle: #bundle), .strings), text]
        case .simulatorButton: [Field("button", String(localized: "Button", bundle: #bundle)), udid]
        case .simulatorSettings:
            [Field("setting", String(localized: "Setting", bundle: #bundle)),
             Field("value", String(localized: "Value", bundle: #bundle)), udid]
        case .simulatorApp:
            [Field("action", String(localized: "Action", bundle: #bundle)),
             Field("value", String(localized: "Value", bundle: #bundle)), udid]
        case .simulatorFold:
            [Field("pose", String(localized: "Pose", bundle: #bundle)),
             number("angle", String(localized: "Angle", bundle: #bundle)), udid]
        case .simulatorRotate:
            [Field("orientation", String(localized: "Orientation", bundle: #bundle)),
             Field("direction", String(localized: "Direction", bundle: #bundle)), udid]
        case .simulatorRecover, .simulatorErase: [udid]
        case .simulatorKeep: [udid, number("minutes", String(localized: "Minutes", bundle: #bundle))]
        case .simulatorServices:
            [Field("keep", String(localized: "Keep running", bundle: #bundle), .strings),
             Field("off", String(localized: "Turn off", bundle: #bundle), .strings),
             Field("default", String(localized: "Back to default", bundle: #bundle), .strings),
             Field("requires", String(localized: "Check app features", bundle: #bundle), .strings)]
        case .workspaceOpen:
            [Field("kind", String(localized: "Kind", bundle: #bundle)), path, region,
             Field("preset", String(localized: "Preset", bundle: #bundle)), reveal]
        case .workspaceClose, .workspaceReveal: [tab]
        case .workspaceMove: [tab, region, number("index", String(localized: "Position", bundle: #bundle))]
        case .workspaceRegion:
            [region, Field("collapsed", String(localized: "Collapsed", bundle: #bundle), .bool),
             number("fraction", String(localized: "Size", bundle: #bundle))]
        case .sessionRename: [Field("title", String(localized: "Title", bundle: #bundle))]
        case .sessionCompact:
            [number("min_tokens", String(localized: "Minimum tokens", bundle: #bundle)),
             Field("focus", String(localized: "Keep", bundle: #bundle), .text),
             Field("next", String(localized: "Then", bundle: #bundle), .text)]
        case .sessionReport:
            [Field("state", String(localized: "State", bundle: #bundle)),
             Field("summary", String(localized: "Summary", bundle: #bundle), .text),
             Field("confirm", String(localized: "Work left confirmed", bundle: #bundle), .bool)]
        case .sessionPlan:
            [Field("summary", String(localized: "Summary", bundle: #bundle)), Field("mode", String(localized: "Mode", bundle: #bundle)),
             Field("sessions", String(localized: "Sessions", bundle: #bundle), .sessions)]
        case .sessionCreate:
            [Field("project", String(localized: "Project", bundle: #bundle)),
             Field("base", String(localized: "Base branch", bundle: #bundle)),
             Field("project_root", String(localized: "Project root", bundle: #bundle), .bool),
             Field("provider", String(localized: "Provider", bundle: #bundle)), Field("model", String(localized: "Model", bundle: #bundle)),
             Field("effort", String(localized: "Effort", bundle: #bundle)),
             Field("completion", String(localized: "Report back", bundle: #bundle), .text),
             Field("prompt", String(localized: "Prompt", bundle: #bundle), .text)]
        case .sessionSend: [session, agent, Field("text", String(localized: "Message", bundle: #bundle), .text)]
        case .sessionStop, .sessionArchive: [session]
        case .agentCreate:
            [Field("name", String(localized: "Name", bundle: #bundle)), Field("provider", String(localized: "Provider", bundle: #bundle)), Field("model", String(localized: "Model", bundle: #bundle)),
             Field("effort", String(localized: "Effort", bundle: #bundle)),
             Field("completion", String(localized: "Report back", bundle: #bundle), .text),
             Field("prompt", String(localized: "Prompt", bundle: #bundle), .text)]
        case .agentClose: [agent, Field("stop_work", String(localized: "Stop its work", bundle: #bundle), .bool)]
        case .diskPrune: [Field("dry_run", String(localized: "Dry run", bundle: #bundle), .bool)]
        case .historySearch:
            [Field("query", String(localized: "Search", bundle: #bundle)), session,
             agent, Field("project", String(localized: "Project", bundle: #bundle)),
             number("limit", String(localized: "Limit", bundle: #bundle)), Field("cursor", String(localized: "Page", bundle: #bundle))]
        case .historyRead:
            [session, agent,
             Field("conversation", String(localized: "Conversation", bundle: #bundle)),
             number("around", String(localized: "Around", bundle: #bundle)), number("before", String(localized: "Before", bundle: #bundle)),
             number("after", String(localized: "After", bundle: #bundle)), number("limit", String(localized: "Limit", bundle: #bundle))]
        case .projectSettings:
            [Field("set", String(localized: "Set", bundle: #bundle), .settings), Field("unset", String(localized: "Unset", bundle: #bundle), .strings),
             Field("scope", String(localized: "Scope", bundle: #bundle))]
        case .panelOpen: [Field("id", String(localized: "Panel", bundle: #bundle)), Field("props", String(localized: "Props", bundle: #bundle), .object), region]
        case .projectRequest: projectRequestFields
        case .projectSetupFiles: [Field("files", String(localized: "Files", bundle: #bundle), .strings), Field("tool_files", String(localized: "Other tools' files", bundle: #bundle), .strings)]
        case .panelCheck: panelCheckFields
        case .panelRead: [tab]
        case .mergeQueueSubmit: mergeQueueSubmitFields
        case .editorSelect:
            [path, number("line", String(localized: "Line", bundle: #bundle)), number("column", String(localized: "Column", bundle: #bundle)),
             number("end_line", String(localized: "End line", bundle: #bundle)), number("end_column", String(localized: "End column", bundle: #bundle))]
        }
    }

    private static var panelCheckFields: [Field] {
        [Field("id", String(localized: "Panel", bundle: #bundle)), Field("event", String(localized: "Event", bundle: #bundle), .object),
         Field("state", String(localized: "State", bundle: #bundle), .object), Field("props", String(localized: "Props", bundle: #bundle), .object),
         Field("screenshot", String(localized: "Picture", bundle: #bundle), .bool), Field("width", String(localized: "Width", bundle: #bundle), .number),
         Field("height", String(localized: "Height", bundle: #bundle), .number), Field("appearance", String(localized: "Appearance", bundle: #bundle))]
    }

    private static var mergeQueueSubmitFields: [Field] {
        [Field("verify", String(localized: "Verify command", bundle: #bundle), .text),
         Field("verified", String(localized: "Already verified", bundle: #bundle), .bool),
         Field("outcome", String(localized: "Outcome once landed", bundle: #bundle)),
         Field("summary", String(localized: "Summary", bundle: #bundle), .text)]
    }

    // MARK: Words

    private var words: (name: String, question: String) {
        switch tool {
        case .browserOpen: (String(localized: "Open a page", bundle: #bundle), String(localized: "Allow this page to be opened?", bundle: #bundle))
        case .browserList: (String(localized: "List browser tabs", bundle: #bundle), String(localized: "Allow the browser tabs to be listed?", bundle: #bundle))
        case .browserSnapshot: (String(localized: "Read the page", bundle: #bundle), String(localized: "Allow the page to be read?", bundle: #bundle))
        case .browserClick: (String(localized: "Click on the page", bundle: #bundle), String(localized: "Allow this click?", bundle: #bundle))
        case .browserType: (String(localized: "Type into the page", bundle: #bundle), String(localized: "Allow this typing?", bundle: #bundle))
        case .browserPressKey: (String(localized: "Press a key", bundle: #bundle), String(localized: "Allow this key press?", bundle: #bundle))
        case .browserScroll: (String(localized: "Scroll the page", bundle: #bundle), String(localized: "Allow the page to be scrolled?", bundle: #bundle))
        case .browserWaitFor: (String(localized: "Wait for the page", bundle: #bundle), String(localized: "Allow waiting for the page?", bundle: #bundle))
        case .browserNavigate: (String(localized: "Go to a page", bundle: #bundle), String(localized: "Allow going to this page?", bundle: #bundle))
        case .browserBack: (String(localized: "Go back a page", bundle: #bundle), String(localized: "Allow going back?", bundle: #bundle))
        case .browserForward: (String(localized: "Go forward a page", bundle: #bundle), String(localized: "Allow going forward?", bundle: #bundle))
        case .browserReload: (String(localized: "Reload the page", bundle: #bundle), String(localized: "Allow the page to be reloaded?", bundle: #bundle))
        case .browserScreenshot: (String(localized: "Take a page screenshot", bundle: #bundle), String(localized: "Allow a screenshot of the page?", bundle: #bundle))
        case .simulatorList: (String(localized: "List simulators", bundle: #bundle), String(localized: "Allow the simulators to be listed?", bundle: #bundle))
        case .simulatorOpen: (String(localized: "Open a simulator", bundle: #bundle), String(localized: "Allow a simulator to be opened?", bundle: #bundle))
        case .simulatorClose: (String(localized: "Shut down a simulator", bundle: #bundle), String(localized: "Allow this simulator to be shut down?", bundle: #bundle))
        case .simulatorScreenshot: (String(localized: "Take a simulator screenshot", bundle: #bundle), String(localized: "Allow a screenshot of the simulator?", bundle: #bundle))
        case .simulatorTap: (String(localized: "Tap the simulator", bundle: #bundle), String(localized: "Allow this tap?", bundle: #bundle))
        case .simulatorSwipe: (String(localized: "Swipe the simulator", bundle: #bundle), String(localized: "Allow this swipe?", bundle: #bundle))
        case .simulatorType: (String(localized: "Type in the simulator", bundle: #bundle), String(localized: "Allow typing in the simulator?", bundle: #bundle))
        case .simulatorButton: (String(localized: "Press a simulator button", bundle: #bundle), String(localized: "Allow this button press?", bundle: #bundle))
        case .simulatorUITree: (String(localized: "Read the simulator screen", bundle: #bundle), String(localized: "Allow the simulator screen to be read?", bundle: #bundle))
        case .simulatorRun: (String(localized: "Run simulator steps", bundle: #bundle), String(localized: "Allow these simulator steps?", bundle: #bundle))
        case .simulatorSettings: (String(localized: "Change a simulator setting", bundle: #bundle), String(localized: "Allow this setting to be changed?", bundle: #bundle))
        case .simulatorApp: (String(localized: "Control a simulator app", bundle: #bundle), String(localized: "Allow this app action?", bundle: #bundle))
        case .simulatorFold: (String(localized: "Fold the simulator", bundle: #bundle), String(localized: "Allow the simulator to be folded?", bundle: #bundle))
        case .simulatorRotate: (String(localized: "Rotate the simulator", bundle: #bundle), String(localized: "Allow the simulator to be rotated?", bundle: #bundle))
        case .simulatorRecover: (String(localized: "Restart the simulator helper", bundle: #bundle), String(localized: "Allow the simulator helper to be restarted?", bundle: #bundle))
        case .simulatorErase: (String(localized: "Erase a simulator", bundle: #bundle), String(localized: "Allow this simulator's apps and data to be erased?", bundle: #bundle))
        case .simulatorKeep: (String(localized: "Keep a simulator booted", bundle: #bundle), String(localized: "Allow the simulator to stay booted?", bundle: #bundle))
        case .simulatorServices: (String(localized: "Change simulator services", bundle: #bundle), String(localized: "Allow the project's simulator services to change?", bundle: #bundle))
        case .workspaceLayout: (String(localized: "Read the workspace", bundle: #bundle), String(localized: "Allow the workspace layout to be read?", bundle: #bundle))
        case .workspaceOpen: (String(localized: "Open a tab", bundle: #bundle), String(localized: "Allow this tab to be opened?", bundle: #bundle))
        case .workspaceClose: (String(localized: "Close a tab", bundle: #bundle), String(localized: "Allow this tab to be closed?", bundle: #bundle))
        case .workspaceMove: (String(localized: "Move a tab", bundle: #bundle), String(localized: "Allow this tab to be moved?", bundle: #bundle))
        case .workspaceReveal: (String(localized: "Show a tab", bundle: #bundle), String(localized: "Allow this tab to be shown?", bundle: #bundle))
        case .workspaceRegion: (String(localized: "Change a region", bundle: #bundle), String(localized: "Allow this region to be changed?", bundle: #bundle))
        case .sessionRename: (String(localized: "Rename this session", bundle: #bundle), String(localized: "Allow this session to be renamed?", bundle: #bundle))
        case .sessionCompact: (String(localized: "Compact the conversation", bundle: #bundle), String(localized: "Allow the conversation to be compacted?", bundle: #bundle))
        case .sessionReport: (String(localized: "Report the outcome", bundle: #bundle), String(localized: "Allow this report?", bundle: #bundle))
        // Never "ask for": under the `allow` policy or an approved plan, Allow starts it with no further card (ADR 0032).
        case .sessionPlan: (String(localized: "Plan new sessions", bundle: #bundle), String(localized: "Allow these sessions to be planned and started?", bundle: #bundle))
        case .sessionCreate: (String(localized: "Start a new session", bundle: #bundle), String(localized: "Allow a new session to be started?", bundle: #bundle))
        case .sessionList: (String(localized: "List sessions", bundle: #bundle), String(localized: "Allow the sessions to be listed?", bundle: #bundle))
        case .sessionSend: (String(localized: "Send a message", bundle: #bundle), String(localized: "Allow this message to be sent?", bundle: #bundle))
        case .sessionStop: (String(localized: "Stop a session", bundle: #bundle), String(localized: "Allow this session to be stopped?", bundle: #bundle))
        case .sessionArchive: (String(localized: "Archive a session", bundle: #bundle), String(localized: "Allow this session to be archived?", bundle: #bundle))
        case .agentCreate: (String(localized: "Add an agent", bundle: #bundle), String(localized: "Allow an agent to be added to this session?", bundle: #bundle))
        case .agentClose: (String(localized: "Close an agent", bundle: #bundle), String(localized: "Allow this agent to be closed?", bundle: #bundle))
        case .diskUsage: (String(localized: "Measure disk usage", bundle: #bundle), String(localized: "Allow disk usage to be measured?", bundle: #bundle))
        case .diskPrune: (String(localized: "Prune disk files", bundle: #bundle), String(localized: "Allow disposable files to be deleted?", bundle: #bundle))
        case .historySearch: (String(localized: "Search history", bundle: #bundle), String(localized: "Allow this Mac's conversation history to be searched?", bundle: #bundle))
        case .historyRead: (String(localized: "Read history", bundle: #bundle), String(localized: "Allow a stored conversation to be read?", bundle: #bundle))
        case .editorSelection: (String(localized: "Read your editor selection", bundle: #bundle), String(localized: "Allow your editor selection to be read?", bundle: #bundle))
        case .projectSettings: (String(localized: "Change project settings", bundle: #bundle), String(localized: "Allow the project's settings to change?", bundle: #bundle))
        case .projectRequest: (String(localized: "Ask for a project", bundle: #bundle), String(localized: "Allow the agent to ask you for a project?", bundle: #bundle))
        case .projectSetupFiles: (String(localized: "Note what the setup relies on", bundle: #bundle), String(localized: "Allow these files to be watched for changes to the setup?", bundle: #bundle))
        case .projectSetupTest: (String(localized: "Test the project's setup", bundle: #bundle), String(localized: "Allow the project's setup to run in a throwaway worktree?", bundle: #bundle))
        case .editorSelect: (String(localized: "Select text in a file", bundle: #bundle), String(localized: "Allow this file to be shown with this text selected?", bundle: #bundle))
        case .panelList: (String(localized: "List panels", bundle: #bundle), String(localized: "Allow this session's panels to be listed?", bundle: #bundle))
        case .panelOpen: (String(localized: "Open a panel", bundle: #bundle), String(localized: "Allow this panel to be opened?", bundle: #bundle))
        case .panelCheck: (String(localized: "Check a panel", bundle: #bundle), String(localized: "Allow this panel's program to run once?", bundle: #bundle))
        case .mergeQueueSubmit: (String(localized: "Submit to the merge queue", bundle: #bundle), String(localized: "Allow this session's work to be submitted for landing?", bundle: #bundle))
        case .mergeQueueStatus: (String(localized: "Check the merge queue", bundle: #bundle), String(localized: "Allow this session's place in the merge queue to be read?", bundle: #bundle))
        case .mergeQueueRemove: (String(localized: "Leave the merge queue", bundle: #bundle), String(localized: "Allow this session's work to be taken out of the merge queue?", bundle: #bundle))
        case .panelRead: (String(localized: "Read a panel", bundle: #bundle), String(localized: "Allow this panel tab to be read?", bundle: #bundle))
        }
    }
}
