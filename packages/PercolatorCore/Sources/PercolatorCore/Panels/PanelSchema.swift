import Foundation
import PercolatorProtocol

/// The JSON Schemas (2020-12) panel authors' editors and agents check against (ADR 0050, #1431): `panel.json` and the view
/// tree a program prints. Built here from the types that read them: enum values from `allCases`, verbs from
/// `PanelCommand.Verb`, limits from their constants; `PanelSchemaTests` fails when a type and its schema disagree (every
/// property known to both, every value round-tripping). The daemon writes them to `<home>/schemas` (`install`);
/// `website/public/schemas` holds the published copies (golden-tested): never hand-edit either.
enum PanelSchema {
    static let baseURL = "https://butitworks.com/percolator/schemas/"
    static let treeFile = "panel-tree.schema.json"
    static let manifestFile = "panel.schema.json"
    static let nodeKinds = ["list", "table", "detail", "form", "grid", "board", "empty", "loading", "error"]

    /// Every schema by its file name.
    static var files: [(name: String, schema: JSONValue)] { [(manifestFile, manifest), (treeFile, tree)] }

    /// A schema as written to disk: sorted keys, indented, trailing newline (stable, so diffs and goldens are).
    static func encoded(_ schema: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // A JSONValue always encodes.
        return ((try? encoder.encode(schema)) ?? Data()) + Data("\n".utf8)
    }

    /// Writes each schema into `folder` (made when missing), only when its bytes differ from what is there; returns the
    /// names written.
    @discardableResult
    static func install(in folder: URL) throws -> [String] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [String] = []
        for (name, schema) in files {
            let file = folder.appending(path: name, directoryHint: .notDirectory)
            let data = encoded(schema)
            if (try? Data(contentsOf: file)) == data { continue }
            try data.write(to: file, options: .atomic)
            written.append(name)
        }
        return written
    }

    // MARK: - panel.json

    static var manifest: JSONValue {
        var root = object(
            "A native panel's panel.json: what its program is and how Percolator runs it.",
            [
                "$schema": string("This schema's URL, for editors; Percolator ignores it."),
                "panelAPI": integer("The view tree API the program prints.", min: 1, max: PanelTree.currentAPI),
                "title": string("The tab's title.", maxLength: 200, example: "Pull requests"),
                "symbol": string("An SF Symbol for the tab.", maxLength: 100, example: "arrow.triangle.pull"),
                "run": ["oneOf": [
                    string("The program: a path in the panel's folder (./panel.py) or a name on PATH.", example: "./panel.sh"),
                    list(string(), "The program and its arguments, never a shell line.", minItems: 1, maxItems: 64),
                ]],
                "timeout": number(
                    "Seconds a run may take (default \(seconds(PanelManifest.defaultTimeout))); more than \(seconds(PanelManifest.maxTimeout)) is capped.",
                    exclusiveMin: 0, example: 60),
                "props": [
                    "type": "object",
                    "description": "Props by name. A run gets the default, or the value set in Settings, or the tab's own (from panel.open).",
                    "additionalProperties": oneOf([
                        ref("prop"),
                        ["type": ["string", "number", "boolean", "array", "null"], "description": "Shorthand for a plain default."],
                    ]),
                    "examples": [["state": ["default": "open", "ask": true]]],
                ],
                "refresh": [
                    "description": "When an open tab reruns on its own: an interval in seconds, or an object.",
                    "oneOf": [number("The interval in seconds.", exclusiveMin: 0, example: 300), ref("refresh")],
                ],
                "words": list(string(maxLength: 100), "Extra words the palette matches.", maxItems: 32),
                "capabilities": list(
                    [
                        "type": "string",
                        "description": "A verb that reaches past the panel; the others (open.file, panel.open, copy, refresh, callback) need no declaring.",
                        "enum": Node(values: PanelCommand.Verb.allCases.filter(\.needsCapability).map(\.rawValue)),
                    ],
                    "The verbs the panel's buttons may run: a click on any other is refused. [] declares none; the program itself isn't limited.",
                    maxItems: 32),
                "images": boolean(
                    "true: before fetching a picture its Markdown names, Percolator runs the program with an image event, and it may answer "
                        + "another address and request headers. Without it pictures are fetched as written."),
                "context": list(
                    enumeration(
                        PanelContextField.allCases.map(\.rawValue),
                        "sessions: the project's sessions (context.sessions); tabs: the session's open tabs (context.tabs); "
                            + "workItems: the host's sessions on an issue, in every project (context.workItems)."),
                    "Percolator state the program reads on stdin; each reruns the tab when it changes. Read-only.", maxItems: 16),
            ],
            required: ["panelAPI", "title", "run", "capabilities"])
        root.add(header(file: manifestFile, title: "Percolator panel.json"))
        root["$defs"] = ["refresh": object(
            "When an open tab reruns on its own.",
            [
                "every": number(
                    "The interval in seconds (\(seconds(PanelRefreshSpec.minimumInterval)) to 86400).", exclusiveMin: 0, example: 300),
                "hidden": [
                    "type": "string",
                    "description": "While the tab isn't shown: backoff (the default: the gap doubles up to 30 min), always or paused.",
                    "enum": Node(values: PanelRefreshMode.allCases.map(\.rawValue)),
                    "examples": ["always"],
                ],
                "watch": list(
                    string("A path relative to the checkout; . is the whole checkout.", example: "Sources"),
                    "Paths in the session's checkout whose changes rerun the tab.", maxItems: PanelRefreshSpec.maxWatchPaths),
                "on": list(
                    enumeration(
                        PanelRefreshSpec.Event.allCases.map(\.rawValue),
                        "git: the session's git state changed; agent: an agent finished a turn; "
                            + "sessions: a session of the project changed; tabs: the session's tabs changed; "
                            + "workItems: a session on an issue came or went, in any project."),
                    "Session events that rerun the tab."),
            ]),
            "prop": object(
                "One prop: its default and how it is edited on the form that opens the panel and in Settings.",
                [
                    "default": ["description": "Its value until one is set in Settings; an object default goes here too.", "examples": ["open"]],
                    "ask": boolean("Ask for it when a person opens the panel; otherwise it is applied silently."),
                    "kind": enumeration(
                        PanelPropKind.allCases.map(\.rawValue), "How it is edited (default: toggle for a true or false default, else text)."),
                    "label": string("Shown instead of the name.", maxLength: 200, example: "State"),
                    "help": string("A footnote under the field.", maxLength: 500),
                    "options": list(ref("option"), "A picker's choices.", minItems: 1, maxItems: PanelPropsSpec.maxOptions),
                    "choices": [
                        "description": "A text prop whose choices the program lists: its settings run it with a choices event. Any text can still be typed.",
                        "oneOf": [boolean("true: they depend on no other prop."), ref("choices")],
                    ],
                ],
                required: ["default"]),
            "choices": object(
                "What a prop's choices depend on.",
                ["dependsOn": list(
                    string("Another prop's name.", example: "project"), "The props whose change loads the choices again.",
                    maxItems: PanelPropsSpec.maxDependsOn)]),
            "option": option]
        return root.value
    }

    private static var option: Node {
        object(
            "One choice of a segmented control or picker.",
            ["value": string(), "title": string(), "symbol": string(),
             "section": string("Toolbar pickers only: the heading it is listed under."),
             "shortTitle": string("Toolbar pickers only: its title under that heading; the closed menu shows title.")],
            required: ["value", "title"])
    }

    // MARK: - View tree

    static var tree: JSONValue {
        var root = object(
            "One view tree a panel program prints on stdout.",
            [
                "$schema": string("This schema's URL, for editors; Percolator ignores it."),
                "panelAPI": integer("Equal to panel.json's panelAPI.", min: 1, max: PanelTree.currentAPI),
                "badge": ref("badge", "The badge on the panel's tab."),
                "toolbar": list(ref("toolbarItem"), "Controls above the body; their values come back as the tab's state."),
                "body": ref("node"),
                "then": ref("chainableVerb", "A callback run's one verb to run next under the same click."),
                "stale": boolean("True: this shows what was fetched last. Percolator runs the panel once more at once, as a refresh."),
            ],
            required: ["panelAPI", "body"])
        root.add(header(file: treeFile, title: "Percolator panel view tree"))
        root["$defs"] = Node(object: definitions)
        return root.value
    }

    private static var definitions: [String: Node] {
        var defs: [String: Node] = [
            "role": enumeration(PanelRole.allCases.map(\.rawValue), "A colour by meaning; never the only cue."),
            "tint": [
                "type": "string", "pattern": "^#[0-9A-Fa-f]{6}$", "examples": ["#3366CC"],
                "description": "One hex colour; light and dark fills and text are derived from it.",
            ],
            "badge": object(
                "A capsule: text plus a role or a tint.", ["text": string(), "role": ref("role"), "tint": ref("tint")],
                required: ["text"]),
            "icon": object(
                "An SF Symbol; role wins over tint.",
                ["symbol": string(example: "star"), "role": ref("role"), "tint": ref("tint")], required: ["symbol"]),
            "confirm": object(
                "A native confirmation before the action runs.",
                [
                    "title": string(), "message": string(),
                    "button": string("The confirming button's title; the action's by default."),
                    "destructive": boolean("The confirming button is destructive; by default when the action's style is."),
                ],
                required: ["title"]),
            "action": action(kind: nil),
            "option": option,
            "toolbarItem": oneOf(["segmented", "picker", "search", "toggle", "button", "spacer", "menu"].map { ref("toolbar.\($0)") }),
            "toolbar.segmented": choice(kind: "segmented"),
            "toolbar.picker": choice(kind: "picker"),
            "toolbar.search": object(
                "A search field; its text is the tab's state.",
                ["id": string(), "placeholder": string(), "value": string()], required: ["id"], kind: "search"),
            "toolbar.toggle": object(
                "An on/off button; its value is the tab's state.",
                ["id": string(), "title": string(), "symbol": string(), "value": boolean(), "default": boolean(defaultValue)], required: ["id", "title"],
                kind: "toggle"),
            "toolbar.button": action(kind: "button"),
            "toolbar.menu": object(
                "A menu of controls, such as a filter menu: it counts those away from their default and clears them.",
                ["id": string(), "title": string("Its tooltip, and its name in the … menu."), "symbol": string("Its button's symbol."),
                 "items": list(oneOf(PanelToolbarMenu.kinds.sorted().map { ref("toolbar.\($0)") }))],
                required: ["id", "title", "items"], kind: "menu"),
            "toolbar.spacer": object(
                "Pushes the controls after it to the trailing edge, before the primary button; only the first counts.", [:],
                kind: "spacer"),
            "node": oneOf(nodeKinds.map { ref($0) }),
            "headerNode": oneOf(["detail", "form"].map { ref($0) }),
            "rowDetail": oneOf(["detail", "form", "empty", "loading", "error"].map { ref($0) }),
            "list": object(
                "Sections of rows.",
                [
                    "selection": enumeration(PanelSelection.allCases.map(\.rawValue), "How many rows can be selected (none by default)."),
                    "header": list(ref("headerNode"), "Up to two detail or form nodes above the first section.", maxItems: 2),
                    "sections": list(ref("section")),
                ],
                required: ["sections"], kind: "list"),
            "table": object(
                "Rows with columns: a list's sections, each row's values in its cells. The program sorts: the person's choice comes "
                    + "back in the state under the table's id, as [{\"column\": \"status\", \"descending\": true}], first column first.",
                [
                    "id": string("Unlike any toolbar control's."),
                    "columns": list(
                        ref("tableColumn"),
                        "In order, after the title's; one with the id title names that column and makes it sortable. Ids unique."),
                    "sort": list(
                        ref("tableSort"), "The order of the rows when the person chose none.", maxItems: PanelTableSort.maxColumns),
                    "sticky": integer(
                        "How many columns stay while the others scroll sideways, counting the title's (1 by default, 0 for none). Fewer stay "
                            + "where they would fill the tab.", min: 0),
                    "selection": enumeration(PanelSelection.allCases.map(\.rawValue), "How many rows can be selected (none by default)."),
                    "header": list(ref("headerNode"), "Up to two detail or form nodes above the first section.", maxItems: 2),
                    "sections": list(ref("section")),
                ],
                required: ["id", "columns", "sections"], kind: "table"),
            "tableColumn": object(
                "A column of a table.",
                [
                    "id": string(), "title": string("Its heading."),
                    "width": enumeration(
                        PanelColumnWidth.allCases.map(\.rawValue), "How wide it starts; by default what its cells hold decides."),
                    "hidden": boolean("Hidden until the person shows it."),
                    "sortable": boolean("A click on its heading asks for the rows sorted by it."),
                ],
                required: ["id", "title"]),
            "tableSort": object(
                "One column the rows are sorted by.",
                ["column": string(), "descending": boolean()], required: ["column"]),
            "cell": object(
                "A row's value in one column; none is blank.",
                [
                    "value": ref("accessory"), "badges": list(ref("badge"), "Drawn after value."),
                    "action": ref("action", "Draws the cell as a link, its title when the cell has no value and no badges."),
                ]),
            "section": object(
                "A titled group of rows.",
                [
                    "id": string(), "title": string(), "footer": string(), "collapsible": boolean(),
                    "collapsed": boolean("The initial state; the person's choice is kept after that."),
                    "emptyText": string("Shown when rows is empty; without it an empty section hides."),
                    "rows": list(ref("row")),
                ],
                required: ["id"]),
            "row": object(
                "A row of a list or a table.",
                [
                    "id": string(), "title": string(), "subtitle": string(),
                    "body": string("Plain text under the title, up to 4 lines."),
                    "icon": ref("icon"), "badges": list(ref("badge")), "accessories": list(ref("accessory")),
                    "cells": [
                        "type": "object", "additionalProperties": ref("cell"),
                        "description": "Tables only: its values by column id, drawn in place of body, badges and accessories.",
                        "examples": [["status": ["badges": [["text": "Open", "role": "success"]]]]],
                    ],
                    "actions": list(ref("action")), "check": ref("check"), "disabled": boolean(),
                    "detail": ref("rowDetail", "Shown when the row is selected."),
                    "lazyDetail": boolean("The program draws the detail when the row is selected (a detail event)."),
                    "children": list(ref("row"), "Nested rows under a disclosure, at most \(PanelRow.maxDepth) levels deep; ids unique across the list."),
                    "collapsed": boolean("A row with children: the initial state (default expanded); the person's choice is kept after that."),
                ],
                required: ["id", "title"]),
            "check": object(
                "A leading checkbox; clicking it runs action with the row id and the new value.",
                ["value": boolean(), "action": ref("verb")], required: ["value", "action"]),
            "accessory": oneOf(["text", "date", "count", "symbol", "progress"].map { ref("accessory.\($0)") }),
            "accessory.text": object(nil, ["value": string()], required: ["value"], kind: "text"),
            "accessory.date": object(
                "Drawn relative to now.", ["value": string("An ISO 8601 date.", example: "2026-12-01T09:30:00Z")],
                required: ["value"], kind: "date"),
            "accessory.count": object(nil, ["value": integer(example: 3), "symbol": string()], required: ["value"], kind: "count"),
            "accessory.symbol": object(
                nil, ["symbol": string(), "label": string("Read by VoiceOver.")], required: ["symbol", "label"], kind: "symbol"),
            "accessory.progress": object(
                nil, ["value": number("0 to 1; absent: a spinner.", min: 0, max: 1, example: 0.5)], kind: "progress"),
            "detail": object(
                "Label/value fields, a paragraph and actions.",
                [
                    "title": string(), "subtitle": string(), "fields": list(ref("field")),
                    "text": string("A plain-text paragraph, or Markdown with markdown."),
                    "monospaced": boolean("text in the monospaced font, scrolling sideways."),
                    "markdown": boolean("text is Markdown; monospaced is then ignored. Its web links need open.url in capabilities."),
                    "actions": list(ref("action")),
                    "sections": list(ref("detailSection"), "Titled groups of entries under the text; ids unique in the detail; not drawn in a list's header."),
                ],
                kind: "detail"),
            "detailSection": object(
                "A titled group of a detail's entries, such as comments, reviews or steps.",
                [
                    "id": string(), "title": string(), "note": string("Plain text under the title, such as how many entries are left out."),
                    "entries": list(ref("detailEntry"), "Drawn in order; ids unique in the section."),
                ],
                required: ["id", "entries"]),
            "detailEntry": object(
                "One entry of a detail's section: who or what, when, and its text.",
                [
                    "id": string(), "title": string(), "icon": ref("icon"), "badges": list(ref("badge")),
                    "date": string("An ISO 8601 date.", example: "2026-12-01T09:30:00Z"),
                    "text": string("A plain-text paragraph, or Markdown with markdown."),
                    "monospaced": boolean("text in the monospaced font, scrolling sideways."),
                    "markdown": boolean("text is Markdown; monospaced is then ignored. Its web links need open.url in capabilities."),
                ],
                required: ["id", "title"]),
            "field": object(
                "A label/value line of a detail.",
                [
                    "label": string(), "value": string(), "role": ref("role"), "monospaced": boolean(),
                    "format": enumeration(PanelFieldFormat.allCases.map(\.rawValue), "date: value is an ISO 8601 date."),
                ],
                required: ["label", "value"]),
            "form": object(
                "Inputs and a submit button; submitting runs its action with the values.", formFields,
                required: ["id", "fields", "submit"], kind: "form"),
            "sheetForm": object(
                "A form a button opens in a sheet: a form's fields, without kind.", formFields, required: ["id", "fields", "submit"]),
            "cancel": object("Clears the form back to the tree's values.", ["title": string()], required: ["title"]),
            "input": object(
                "One input of a form.",
                [
                    "kind": enumeration(PanelInputKind.allCases.map(\.rawValue)),
                    "id": string(), "label": string(), "placeholder": string(),
                    "value": [
                        "type": ["string", "boolean"],
                        "description": "A bool for toggle, else a string; a date is yyyy-MM-dd, or ISO 8601 with time.",
                    ],
                    "options": list(ref("option"), "Picker and segmented choices."),
                    "required": boolean(), "disabled": boolean(),
                    "help": string("A footnote under the field."), "error": string("A validation message under the field."),
                    "time": boolean("Date fields: pick a time too."),
                ],
                required: ["kind", "id", "label"]),
            "grid": object("Tiles in columns.", ["tiles": list(ref("tile"))], required: ["tiles"], kind: "grid"),
            "tile": object(
                "A grid tile or a board card.",
                [
                    "id": string(), "title": string(), "subtitle": string(), "icon": ref("icon"),
                    "badges": list(ref("badge")), "accessories": list(ref("accessory"), "Cards only."),
                    "actions": list(ref("action")), "disabled": boolean(),
                    "detail": ref("rowDetail", "Cards only. Shown when the card is selected."),
                    "lazyDetail": boolean("Cards only. The program draws the detail when the card is selected (a detail event with its id as row)."),
                ],
                required: ["id", "title"]),
            "board": object(
                "Columns of cards, moved by dragging when move is set.",
                [
                    "move": string("The callback id a card move runs; absent: cards don't move."),
                    "columns": list(ref("column")),
                ],
                required: ["columns"], kind: "board"),
            "column": object(
                "A column of a board.",
                [
                    "id": string(), "title": string(), "tint": ref("tint"),
                    "limit": integer("Shown as count/limit, in attention when over."),
                    "droppable": boolean("False refuses drops."), "emptyText": string(), "cards": list(ref("tile")),
                ],
                required: ["id", "title"]),
            "empty": object(
                "Nothing to show.",
                ["symbol": string(), "title": string(), "message": string(), "action": ref("action")],
                required: ["title"], kind: "empty"),
            "loading": object("A spinner.", ["title": string()], kind: "loading"),
            "error": object(
                "An error the program drew.",
                ["title": string(), "message": string(), "retry": boolean("Shows Retry, which reruns the last input.")],
                required: ["title"], kind: "error"),
            "verb": oneOf(PanelCommand.Verb.allCases.map { ref("verb.\($0.rawValue)") }),
            "chainableVerb": oneOf(PanelCommand.Verb.allCases.filter(\.isChainable).map { ref("verb.\($0.rawValue)") }),
        ]
        for verb in PanelCommand.Verb.allCases { defs["verb.\(verb.rawValue)"] = schema(of: verb) }
        return defs
    }

    private static var formFields: [String: Node] {
        [
            "id": string(), "title": string(), "fields": list(ref("input")),
            "submit": ref("action", "Needs an action (a form it would open is ignored)."),
            "cancel": ref("cancel"),
        ]
    }

    /// A button: an action's fields, plus `kind` in a toolbar.
    private static func action(kind: String?) -> Node {
        var schema = object(
            kind == nil ? "A button: it runs its action, or opens its form in a sheet." : "A toolbar button.",
            [
                "id": kind == nil ? string("Toolbar buttons only.") : string(),
                "title": string(), "symbol": string(),
                "style": enumeration(PanelActionStyle.allCases.map(\.rawValue)),
                "disabled": boolean(), "confirm": ref("confirm"),
                "action": ref("verb", "The verb a click runs."),
                "form": ref("sheetForm", "A form the button opens in a sheet; then action may be absent."),
            ],
            required: ["title"], kind: kind)
        schema["anyOf"] = [["required": ["action"]], ["required": ["form"]]]
        return schema
    }

    private static let defaultValue = "In a menu: the value that filters nothing. Any other counts as an active filter."

    private static func choice(kind: String) -> Node {
        object(
            kind == "segmented" ? "A segmented control; its value is the tab's state." : "A menu picker; its value is the tab's state.",
            ["id": string(), "title": string(), "value": string(), "default": string(defaultValue),
             "prominent": boolean("Pickers only: what the panel lists depends on it, so it stays visible on iPhone and in a narrow tab."),
             "options": list(ref("option"))],
            required: ["id", "options"], kind: kind)
    }

    /// A verb's fields as `PanelCommand.parse` reads them.
    private static func schema(of verb: PanelCommand.Verb) -> Node {
        var fields: [String: Node] = [:]
        var required: [String] = []
        var extra: [String: Node] = [:]
        let description: String
        switch verb {
        case .sessionCreate:
            description = "Start a session: in project, else the project whose remote matches, else the panel's project."
            fields = [
                "project": string("A project id.", example: "mac:p1"),
                "remote": string("A git remote; the person picks when several projects match.", example: "git@github.com:me/app.git"),
                "name": string(), "prompt": string("The first prompt."),
                "worktree": boolean("A new worktree (true) or the project folder (false); default: a worktree when branch is set."),
                "branch": string("Its branch; an existing one is reused.", example: "fix-login"),
                "provider": string("The agent, e.g. claude or codex.", example: "codex"),
                "issue": string(
                    "The address of the issue it is about, whatever the prompt says.", example: "https://github.com/me/app/issues/42"),
                "autoName": boolean("Name it from the prompt. Unset: the project's setting, for a prompt without a name or branch."),
            ]
            extra["not"] = ["required": ["project", "remote"]]
        case .sessionOpen:
            description = "Show a session, or the newest live session on a branch (a new worktree on it when none)."
            fields = ["session": string("A session id.", example: "mac:s1"), "branch": string(example: "fix-login")]
            extra["oneOf"] = [["required": ["session"]], ["required": ["branch"]]]
        case .openURL:
            description = "Open an http(s) link in a browser tab."
            fields = ["url": string(example: "https://example.com/")]
            required = ["url"]
        case .openFile:
            description = "Open a file of the session in a preview tab, at a line and column (1-based)."
            fields = ["path": string(example: "README.md"), "line": integer(min: 1), "column": integer("Needs line.", min: 1)]
            required = ["path"]
            extra["dependentRequired"] = ["column": ["line"]]
        case .panelOpen:
            description = "Open a panel's tab (the same panel and props reuse one)."
            fields = [
                "panel": string("The panel's folder name.", example: "issues"),
                "props": ["type": "object", "description": Node(string: "Up to \(PanelTab.maxJSONBytes / 1024) KB."), "examples": [["id": "42"]]],
                "region": enumeration(LayoutRegion.allCases.map(\.rawValue)),
            ]
            required = ["panel"]
        case .copy:
            description = "Copy text to the clipboard."
            fields = ["text": string()]
            required = ["text"]
        case .refresh:
            description = "Run the panel again."
        case .callback:
            description = "Run the panel's program with a callback event carrying id and every other field."
            fields = ["id": string()]
            required = ["id"]
        case .terminalRun:
            description = "Run a command in a terminal tab of the session; a click reruns it in the same terminal once it exited."
            fields = [
                "command": string("Run by the login shell.", maxLength: PanelTerminalRun.maxCommandBytes, example: "make test"),
                "terminal": string("The terminal's name (default: the command).", maxLength: PanelTerminalRun.maxNameLength),
                "cwd": string("Relative to the session's folder, or absolute.", example: "Sources"),
                "close": [
                    "type": "string", "enum": ["never", "onSuccess"], "examples": ["onSuccess"],
                    "description": "onSuccess: close the terminal when the command exits 0.",
                ],
            ]
            required = ["command"]
        case .agentPrompt:
            description = "Send a prompt to the session's agent, as if typed (queued while it works)."
            fields = ["text": string()]
            required = ["text"]
        case .composerInsert:
            description = "Put text, or a file of the session as an attachment, in the agent's composer; never sent."
            fields = ["text": string(), "path": string(example: "README.md")]
            extra["oneOf"] = [["required": ["text"]], ["required": ["path"]]]
        case .settingsOpen:
            description = "Show this panel's settings (its props and refresh), as a Configure button does. It changes nothing by itself."
        }
        fields["verb"] = ["const": Node(string: verb.rawValue)]
        var schema = object(description, fields, required: ["verb"] + required)
        // A callback's other fields are its arguments.
        if verb == .callback { schema["additionalProperties"] = true }
        for (key, value) in extra { schema[key] = value }
        return schema
    }

    // MARK: - Builders

    private static func header(file: String, title: String) -> [String: Node] {
        [
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            "$id": Node(string: baseURL + file),
            "title": Node(string: title),
        ]
    }

    /// A closed object: an unknown key is a typo here (Percolator ignores it).
    private static func object(
        _ description: String?, _ properties: [String: Node], required: [String] = [], kind: String? = nil
    ) -> Node {
        var properties = properties
        if let kind { properties["kind"] = ["const": Node(string: kind)] }
        var schema: Node = ["type": "object", "properties": Node(object: properties), "additionalProperties": false]
        let required = (kind == nil ? [] : ["kind"]) + required
        if !required.isEmpty { schema["required"] = Node(values: required) }
        schema["description"] = description.map(Node.init(string:))
        return schema
    }

    private static func string(_ description: String? = nil, maxLength: Int? = nil, example: String? = nil) -> Node {
        var schema: Node = ["type": "string"]
        schema["description"] = description.map(Node.init(string:))
        schema["maxLength"] = maxLength.map(Node.init(number:))
        schema["examples"] = example.map { Node(values: [$0]) }
        return schema
    }

    private static func boolean(_ description: String? = nil) -> Node {
        var schema: Node = ["type": "boolean"]
        schema["description"] = description.map(Node.init(string:))
        return schema
    }

    private static func integer(_ description: String? = nil, min: Int? = nil, max: Int? = nil, example: Int? = nil) -> Node {
        var schema: Node = ["type": "integer"]
        schema["description"] = description.map(Node.init(string:))
        schema["minimum"] = min.map(Node.init(number:))
        schema["maximum"] = max.map(Node.init(number:))
        schema["examples"] = example.map { Node(array: [Node(number: $0)]) }
        return schema
    }

    private static func number(
        _ description: String? = nil, min: Double? = nil, max: Double? = nil, exclusiveMin: Double? = nil, example: Double? = nil
    ) -> Node {
        var schema: Node = ["type": "number"]
        schema["description"] = description.map(Node.init(string:))
        schema["minimum"] = min.map(Node.init(number:))
        schema["maximum"] = max.map(Node.init(number:))
        schema["exclusiveMinimum"] = exclusiveMin.map(Node.init(number:))
        schema["examples"] = example.map { Node(array: [Node(number: $0)]) }
        return schema
    }

    private static func enumeration(_ values: [String], _ description: String? = nil) -> Node {
        var schema: Node = ["type": "string", "enum": Node(values: values)]
        schema["description"] = description.map(Node.init(string:))
        return schema
    }

    private static func list(_ items: Node, _ description: String? = nil, minItems: Int? = nil, maxItems: Int? = nil) -> Node {
        var schema: Node = ["type": "array", "items": items]
        schema["description"] = description.map(Node.init(string:))
        schema["minItems"] = minItems.map(Node.init(number:))
        schema["maxItems"] = maxItems.map(Node.init(number:))
        return schema
    }

    private static func ref(_ name: String, _ description: String? = nil) -> Node {
        var schema: Node = ["$ref": Node(string: "#/$defs/\(name)")]
        schema["description"] = description.map(Node.init(string:))
        return schema
    }

    private static func oneOf(_ schemas: [Node]) -> Node { ["oneOf": Node(array: schemas)] }

    private static func seconds(_ duration: Duration) -> Int { Int(duration.components.seconds) }

    /// A `JSONValue` written with literals (file-local: `JSONValue` itself takes none).
    struct Node: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
        var value: JSONValue

        init(string: String) { value = .string(string) }
        init(number: some BinaryInteger) { value = .number(Double(number)) }
        init(number: Double) { value = .number(number) }
        init(array: [Node]) { value = .array(array.map(\.value)) }
        init(values: [String]) { value = .array(values.map(JSONValue.string)) }
        init(object: [String: Node]) { value = .object(object.mapValues(\.value)) }
        init(stringLiteral value: String) { self.init(string: value) }
        init(booleanLiteral value: Bool) { self.value = .bool(value) }
        init(arrayLiteral elements: Node...) { self.init(array: elements) }
        init(dictionaryLiteral elements: (String, Node)...) {
            self.init(object: Dictionary(elements, uniquingKeysWith: { _, last in last }))
        }

        /// Sets (nil: removes) a key of an object.
        subscript(key: String) -> Node? {
            get { value[key].map { Node(raw: $0) } }
            set {
                guard case .object(var object) = value else { return }
                object[key] = newValue?.value
                value = .object(object)
            }
        }

        mutating func add(_ fields: [String: Node]) {
            for (key, node) in fields { self[key] = node }
        }

        private init(raw: JSONValue) { value = raw }
    }
}
