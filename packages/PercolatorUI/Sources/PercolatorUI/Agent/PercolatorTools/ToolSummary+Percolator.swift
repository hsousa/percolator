import Foundation
import PercolatorClient
import PercolatorProtocol

extension PercolatorTool {
    /// What Claude prefixes an MCP tool of the `percolator` server with.
    static let claudePrefix = "mcp__percolator__"

    /// The tools that act on one thing, sharing a row symbol and a group phrase.
    enum Family: Equatable { case browser, simulator, workspace, sessions, disk, history, editor, project, panels, mergeQueue }

    var family: Family {
        switch self {
        case .browserOpen, .browserList, .browserSnapshot, .browserClick, .browserType, .browserPressKey, .browserScroll,
             .browserWaitFor, .browserNavigate, .browserBack, .browserForward, .browserReload, .browserScreenshot:
            .browser
        case .simulatorList, .simulatorOpen, .simulatorClose, .simulatorScreenshot, .simulatorTap, .simulatorSwipe,
             .simulatorType, .simulatorButton, .simulatorUITree, .simulatorRun, .simulatorSettings, .simulatorApp, .simulatorFold,
             .simulatorRotate, .simulatorRecover, .simulatorErase, .simulatorKeep, .simulatorServices:
            .simulator
        case .workspaceLayout, .workspaceOpen, .workspaceClose, .workspaceMove, .workspaceReveal, .workspaceRegion:
            .workspace
        case .sessionRename, .sessionCompact, .sessionReport, .sessionPlan, .sessionCreate, .sessionList, .sessionSend,
             .sessionStop, .sessionArchive, .agentCreate, .agentClose:
            .sessions
        case .diskUsage, .diskPrune:
            .disk
        case .historySearch, .historyRead:
            .history
        case .editorSelection, .editorSelect:
            .editor
        case .projectSettings, .projectSetupTest, .projectSetupFiles, .projectRequest:
            .project
        case .panelList, .panelOpen, .panelCheck, .panelRead:
            .panels
        case .mergeQueueSubmit, .mergeQueueStatus, .mergeQueueRemove:
            .mergeQueue
        }
    }
}

extension ToolSummary {
    /// The percolator tool a call runs, either provider's shape: Claude names it `mcp__percolator__<tool>`, Codex reports
    /// an `mcpToolCall` item with `server`/`tool`. Anything else (other servers, unknown tool names) is not one.
    static func percolatorTool(_ tool: ToolRow) -> PercolatorTool? {
        if tool.name == "mcpToolCall" {
            guard tool.input["server"]?.stringValue == "percolator" else { return nil }
            return tool.input["tool"]?.stringValue.flatMap(PercolatorTool.init(rawValue:))
        }
        guard tool.name.hasPrefix(PercolatorTool.claudePrefix) else { return nil }
        return PercolatorTool(rawValue: String(tool.name.dropFirst(PercolatorTool.claudePrefix.count)))
    }

    /// Symbol, title and whether it expands, for the percolator MCP server's tools (#67, #318, #950); nil otherwise.
    static func percolatorSummary(_ tool: ToolRow) -> (String, String, Bool)? {
        guard let name = percolatorTool(tool) else { return nil }
        // Codex's `mcpToolCall` nests the tool's arguments under `arguments`; Claude's input is the arguments.
        let arguments = PercolatorArguments(input: tool.input["arguments"] ?? tool.input)
        let expands = name == .browserScreenshot && tool.result?.images?.isEmpty == false
        let symbol = switch name.family {
        case .browser: "globe"
        case .simulator: "iphone"
        case .workspace: "rectangle.split.3x1"
        case .sessions: "bubble.left.and.bubble.right"
        case .disk: "internaldrive"
        case .history: "clock.arrow.circlepath"
        case .editor: "text.cursor"
        case .project: "gearshape"
        case .panels: "rectangle.grid.1x2"
        case .mergeQueue: "arrow.triangle.merge"
        }
        return (symbol, percolatorTitle(name, arguments), expands)
    }

    /// A call's arguments as title words. They are the model's, so unbounded: each is one capped line.
    private struct PercolatorArguments {
        /// Longest ref, key or tab a title shows.
        static let shortLimit = 20
        /// Longest place, id or text a title shows.
        static let longLimit = 60

        let input: JSONValue

        func short(_ name: String) -> String? { input[name]?.stringValue.map { oneLine($0, limit: Self.shortLimit) } }
        func long(_ name: String) -> String? { input[name]?.stringValue.map { oneLine($0, limit: Self.longLimit) } }

        /// The address or file a browser call names. A local file (ADR 0022: `browser_open` `path`, or a file://
        /// address) is named by its file.
        var place: String? {
            (input["url"]?.stringValue.map { BrowserURL.hostAndPort($0) ?? TabPresentation.localFileName($0) ?? $0 }
                ?? input["path"]?.stringValue.map { fileName($0) })
                .map { oneLine($0, limit: Self.longLimit) }
        }
    }

    private static func percolatorTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        switch tool.family {
        case .browser: browserTitle(tool, arguments)
        case .simulator: simulatorTitle(tool, arguments)
        case .workspace: workspaceTitle(tool, arguments)
        case .sessions: sessionTitle(tool, arguments)
        case .disk: diskTitle(tool, arguments)
        case .history: historyTitle(tool, arguments)
        case .editor: editorTitle(tool, arguments)
        case .project: projectTitle(tool, arguments)
        case .panels: panelTitle(tool, arguments)
        case .mergeQueue: mergeQueueTitle(tool)
        }
    }

    /// The merge queue tools (#1591).
    private static func mergeQueueTitle(_ tool: PercolatorTool) -> String {
        switch tool {
        case .mergeQueueSubmit: String(localized: "Submitted to the merge queue", bundle: #bundle)
        case .mergeQueueRemove: String(localized: "Left the merge queue", bundle: #bundle)
        default: String(localized: "Checked the merge queue", bundle: #bundle)
        }
    }

    /// The panel tools (#1426): the panel's name (`id`) or tab, when the call gave one.
    private static func panelTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        let id = arguments.long("id")
        return switch tool {
        case .panelOpen: id.map { String(localized: "Opened panel \($0)", bundle: #bundle) } ?? String(localized: "Opened panel", bundle: #bundle)
        case .panelCheck: id.map { String(localized: "Checked panel \($0)", bundle: #bundle) } ?? String(localized: "Checked panel", bundle: #bundle)
        case .panelRead:
            arguments.short("tab").map { String(localized: "Read panel \($0)", bundle: #bundle) } ?? String(localized: "Read panel", bundle: #bundle)
        default: String(localized: "Listed panels", bundle: #bundle)
        }
    }

    /// `project_settings` (#1382): a call with a non-empty `set` or `unset` changed settings; any other only read them.
    /// `project_setup_test` (#1383) takes none.
    private static func projectTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        if tool == .projectSetupFiles { return String(localized: "Noted what the setup relies on", bundle: #bundle) }
        if tool == .projectRequest {
            return switch arguments.input["action"]?.stringValue {
            case "clone": String(localized: "Asked to clone a repository", bundle: #bundle)
            case "create": String(localized: "Asked to create a project", bundle: #bundle)
            default: String(localized: "Asked to add a project", bundle: #bundle)
            }
        }
        if tool == .projectSetupTest { return String(localized: "Tested the project's setup", bundle: #bundle) }
        let changes = arguments.input["set"]?.objectValue?.isEmpty == false || arguments.input["unset"]?.arrayValue?.isEmpty == false
        return changes ? String(localized: "Changed project settings", bundle: #bundle) : String(localized: "Read project settings", bundle: #bundle)
    }

    private static func historyTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        if tool == .historySearch {
            return arguments.long("query").map { String(localized: "Searched history for \($0)", bundle: #bundle) }
                ?? String(localized: "Searched history", bundle: #bundle)
        }
        return (arguments.long("session") ?? arguments.long("agent")).map { String(localized: "Read the history of \($0)", bundle: #bundle) }
            ?? String(localized: "Read history", bundle: #bundle)
    }

    private static func editorTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        if tool == .editorSelection { return String(localized: "Read your editor selection", bundle: #bundle) }
        return arguments.input["path"]?.stringValue.map { String(localized: "Selected text in \(oneLine(fileName($0), limit: PercolatorArguments.longLimit))", bundle: #bundle) }
            ?? String(localized: "Selected text", bundle: #bundle)
    }

    private static func diskTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        if tool == .diskUsage { return String(localized: "Measured disk usage", bundle: #bundle) }
        if arguments.input["dry_run"]?.boolValue == true { return String(localized: "Listed disposable files", bundle: #bundle) }
        return String(localized: "Pruned disk", bundle: #bundle)
    }

    private static func browserTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        let ref = arguments.short("ref")
        let place = arguments.place
        return switch tool {
        case .browserOpen:
            place.map { String(localized: "Opened \($0)", bundle: #bundle) } ?? String(localized: "Opened page", bundle: #bundle)
        case .browserNavigate:
            place.map { String(localized: "Went to \($0)", bundle: #bundle) } ?? String(localized: "Went to page", bundle: #bundle)
        case .browserList: String(localized: "Listed tabs", bundle: #bundle)
        case .browserSnapshot: String(localized: "Read page", bundle: #bundle)
        case .browserClick:
            ref.map { String(localized: "Clicked \($0)", bundle: #bundle) } ?? String(localized: "Clicked", bundle: #bundle)
        case .browserType:
            ref.map { String(localized: "Typed into \($0)", bundle: #bundle) } ?? String(localized: "Typed", bundle: #bundle)
        case .browserPressKey:
            arguments.short("key").map { String(localized: "Pressed \($0)", bundle: #bundle) }
                ?? String(localized: "Pressed key", bundle: #bundle)
        case .browserScroll: String(localized: "Scrolled page", bundle: #bundle)
        case .browserWaitFor: String(localized: "Waited for page", bundle: #bundle)
        case .browserBack: String(localized: "Went back", bundle: #bundle)
        case .browserForward: String(localized: "Went forward", bundle: #bundle)
        case .browserReload: String(localized: "Reloaded page", bundle: #bundle)
        case .browserScreenshot: String(localized: "Took screenshot", bundle: #bundle)
        default: tool.rawValue
        }
    }

    private static func simulatorTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        switch tool {
        case .simulatorList: return String(localized: "Listed simulators", bundle: #bundle)
        case .simulatorOpen: return String(localized: "Opened simulator", bundle: #bundle)
        case .simulatorClose: return String(localized: "Shut down simulator", bundle: #bundle)
        case .simulatorScreenshot: return String(localized: "Took simulator screenshot", bundle: #bundle)
        case .simulatorTap: return String(localized: "Tapped simulator", bundle: #bundle)
        case .simulatorSwipe: return String(localized: "Swiped simulator", bundle: #bundle)
        case .simulatorType: return String(localized: "Typed in simulator", bundle: #bundle)
        case .simulatorUITree: return String(localized: "Read simulator screen", bundle: #bundle)
        case .simulatorRun:
            let count = arguments.input["steps"]?.arrayValue?.count ?? 0
            return count == 1 ? String(localized: "Ran 1 simulator step", bundle: #bundle)
                : String(localized: "Ran \(count) simulator steps", bundle: #bundle)
        case .simulatorButton:
            return arguments.short("button").map { String(localized: "Pressed \($0)", bundle: #bundle) }
                ?? String(localized: "Pressed simulator button", bundle: #bundle)
        case .simulatorSettings:
            return arguments.short("setting").map { String(localized: "Changed \($0)", bundle: #bundle) }
                ?? String(localized: "Changed simulator setting", bundle: #bundle)
        case .simulatorApp:
            guard let value = arguments.long("value") else { return String(localized: "Controlled simulator app", bundle: #bundle) }
            return switch arguments.input["action"]?.stringValue {
            case "launch": String(localized: "Launched \(value)", bundle: #bundle)
            case "terminate": String(localized: "Terminated \(value)", bundle: #bundle)
            case "openURL": String(localized: "Opened \(value) in simulator", bundle: #bundle)
            default: String(localized: "Controlled simulator app", bundle: #bundle)
            }
        case .simulatorFold:
            if let pose = arguments.short("pose") { return String(localized: "Folded simulator to \(pose)", bundle: #bundle) }
            if let angle = arguments.input["angle"]?.doubleValue, (0 ... 180).contains(angle) {
                return String(localized: "Folded simulator to \(Int(angle.rounded()))°", bundle: #bundle)
            }
            return String(localized: "Folded simulator", bundle: #bundle)
        case .simulatorRotate:
            if let orientation = arguments.short("orientation") { return String(localized: "Rotated simulator to \(orientation)", bundle: #bundle) }
            return switch arguments.input["direction"]?.stringValue {
            case "left": String(localized: "Rotated simulator left", bundle: #bundle)
            case "right": String(localized: "Rotated simulator right", bundle: #bundle)
            default: String(localized: "Rotated simulator", bundle: #bundle)
            }
        case .simulatorRecover: return String(localized: "Restarted simulator helper", bundle: #bundle)
        case .simulatorErase: return String(localized: "Erased simulator", bundle: #bundle)
        case .simulatorKeep:
            if let minutes = arguments.input["minutes"]?.doubleValue, minutes.isFinite, (1 ... 120).contains(minutes) {
                return String(localized: "Kept simulator booted for \(Int(minutes.rounded())) min", bundle: #bundle)
            }
            return String(localized: "Kept simulator booted", bundle: #bundle)
        case .simulatorServices:
            let changes = ["keep", "off", "default"].contains { arguments.input[$0]?.arrayValue?.isEmpty == false }
            if changes { return String(localized: "Changed simulator services", bundle: #bundle) }
            return arguments.input["requires"]?.arrayValue?.isEmpty == false
                ? String(localized: "Checked simulator app features", bundle: #bundle) : String(localized: "Listed simulator services", bundle: #bundle)
        default: return tool.rawValue
        }
    }

    private static func workspaceTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        let tab = arguments.short("tab")
        let region = arguments.short("region")
        switch tool {
        case .workspaceLayout: return String(localized: "Read workspace", bundle: #bundle)
        case .workspaceOpen:
            return arguments.short("kind").map { String(localized: "Opened \($0)", bundle: #bundle) }
                ?? String(localized: "Opened tab", bundle: #bundle)
        case .workspaceClose:
            return tab.map { String(localized: "Closed \($0)", bundle: #bundle) } ?? String(localized: "Closed tab", bundle: #bundle)
        case .workspaceMove:
            guard let tab else { return String(localized: "Moved tab", bundle: #bundle) }
            return region.map { String(localized: "Moved \(tab) to \($0)", bundle: #bundle) } ?? String(localized: "Moved \(tab)", bundle: #bundle)
        case .workspaceReveal:
            return tab.map { String(localized: "Showed \($0)", bundle: #bundle) } ?? String(localized: "Showed tab", bundle: #bundle)
        case .workspaceRegion:
            guard let region else { return String(localized: "Changed region", bundle: #bundle) }
            return switch arguments.input["collapsed"]?.boolValue {
            case true?: String(localized: "Collapsed \(region)", bundle: #bundle)
            case false?: String(localized: "Showed \(region)", bundle: #bundle)
            case nil: String(localized: "Resized \(region)", bundle: #bundle)
            }
        default: return tool.rawValue
        }
    }

    private static func sessionTitle(_ tool: PercolatorTool, _ arguments: PercolatorArguments) -> String {
        let session = arguments.long("session"), agent = arguments.long("agent")
        let prompt = arguments.input["prompt"]?.stringValue?.split(whereSeparator: \.isNewline).first
            .map { oneLine(String($0), limit: PercolatorArguments.longLimit) }
        switch tool {
        case .agentCreate:
            return (arguments.long("name") ?? prompt).map { String(localized: "Asked for an agent: \($0)", bundle: #bundle) } ?? String(localized: "Asked for an agent", bundle: #bundle)
        case .agentClose:
            return agent.map { String(localized: "Closed agent \($0)", bundle: #bundle) } ?? String(localized: "Closed an agent", bundle: #bundle)
        case .sessionRename:
            return arguments.long("title").map { String(localized: "Renamed session to \($0)", bundle: #bundle) }
                ?? String(localized: "Renamed session", bundle: #bundle)
        case .sessionCompact: return String(localized: "Asked to compact", bundle: #bundle)
        case .sessionReport:
            return arguments.short("state").map { String(localized: "Reported session \($0)", bundle: #bundle) }
                ?? String(localized: "Reported session", bundle: #bundle)
        case .sessionPlan:
            guard let planned = arguments.input["sessions"]?.arrayValue else {
                return String(localized: "Planned sessions", bundle: #bundle)
            }
            let count = planned.count, agents = planned.count { $0["agent"]?.boolValue == true }
            if agents > 0 {
                guard agents == count else { return String(localized: "Planned \(count) sessions and agents", bundle: #bundle) }
                return count == 1 ? String(localized: "Planned 1 agent", bundle: #bundle) : String(localized: "Planned \(count) agents", bundle: #bundle)
            }
            return count == 1 ? String(localized: "Planned 1 session", bundle: #bundle)
                : String(localized: "Planned \(count) sessions", bundle: #bundle)
        case .sessionCreate:
            // "Asked": the person may still have to allow it.
            return prompt.map { String(localized: "Asked for a session: \($0)", bundle: #bundle) }
                ?? String(localized: "Asked for a session", bundle: #bundle)
        case .sessionList: return String(localized: "Listed sessions", bundle: #bundle)
        case .sessionSend:
            return (agent ?? session).map { String(localized: "Sent a message to \($0)", bundle: #bundle) }
                ?? String(localized: "Sent a message", bundle: #bundle)
        case .sessionStop:
            return session.map { String(localized: "Stopped \($0)", bundle: #bundle) } ?? String(localized: "Stopped session", bundle: #bundle)
        case .sessionArchive:
            return session.map { String(localized: "Archived \($0)", bundle: #bundle) } ?? String(localized: "Archived session", bundle: #bundle)
        default: return tool.rawValue
        }
    }
}
