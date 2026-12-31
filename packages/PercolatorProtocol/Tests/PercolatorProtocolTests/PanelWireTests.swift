import Foundation
import Testing
@testable import PercolatorProtocol

/// Panel view trees, panel tabs and their requests on the wire (202, #1416, ADR 0050).
@Suite(.timeLimit(.minutes(1))) struct PanelWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let tab = PanelTabID(host: host, local: "pn1")
    static let base = #"{"id":"h:s","projectID":"h:p","name":"n","workspace":{"root":{}},"status":"idle","agents":[],"createdAt":"1970-01-01T00:00:00.000Z","lastActivityAt":"1970-01-01T00:00:00.000Z""#

    /// Every node, toolbar item, field and accessory kind with every field set, written as the encoder writes it back
    /// (tints uppercase): decoding and encoding it again gives the same JSON.
    static let everyKind = #"""
    {
      "panelAPI": 1,
      "badge": { "text": "12", "role": "attention" },
      "toolbar": [
        { "kind": "segmented", "id": "scope", "title": "Scope", "value": "mine",
          "options": [ { "value": "mine", "title": "Mine" }, { "value": "all", "title": "All", "symbol": "tray.full" } ] },
        { "kind": "picker", "id": "sort", "title": "Sort", "value": "updated", "default": "updated", "prominent": true,
          "options": [ { "value": "updated", "title": "Last Updated", "section": "Dates", "shortTitle": "Updated" } ] },
        { "kind": "search", "id": "query", "placeholder": "Filter", "value": "" },
        { "kind": "toggle", "id": "drafts", "title": "Drafts", "symbol": "pencil.circle", "value": true },
        { "kind": "spacer" },
        { "kind": "menu", "id": "filters", "title": "Filter", "symbol": "line.3.horizontal.decrease", "items": [
          { "kind": "picker", "id": "state", "title": "State", "value": "open", "default": "open", "options": [ { "value": "open", "title": "Open" } ] },
          { "kind": "toggle", "id": "mine", "title": "Mine", "value": true, "default": false },
          { "kind": "button", "id": "sync", "title": "Sync", "action": { "verb": "refresh" } } ] },
        { "kind": "button", "id": "new", "title": "New", "symbol": "plus", "style": "primary", "disabled": false,
          "confirm": { "title": "Sure?", "message": "Really.", "button": "Go" }, "action": { "verb": "callback", "id": "new" } },
        { "kind": "button", "id": "branch", "title": "New Branch",
          "form": { "id": "branch", "title": "New Branch", "fields": [ { "kind": "text", "id": "name", "label": "Name", "required": true } ],
                    "submit": { "title": "Create", "action": { "verb": "callback", "id": "branch" } } } }
      ],
      "body": {
        "kind": "list", "selection": "multi",
        "header": [
          { "kind": "detail", "title": "Summary", "fields": [ { "label": "Open", "value": "3" } ] },
          { "kind": "form", "id": "add", "fields": [ { "kind": "text", "id": "title", "label": "Title", "value": "" } ],
            "submit": { "title": "Add", "action": { "verb": "callback", "id": "add" } } }
        ],
        "sections": [
          { "id": "a", "title": "A", "footer": "F", "collapsible": true, "collapsed": false, "emptyText": "None", "rows": [
            { "id": "r1", "title": "Row", "subtitle": "Sub", "body": "Body", "disabled": false, "lazyDetail": false,
              "icon": { "symbol": "circle", "role": "success", "tint": "#2F9E44" },
              "badges": [ { "text": "Ready", "role": "success" }, { "text": "tag", "tint": "#7048E8" } ],
              "accessories": [
                { "kind": "text", "value": "t" }, { "kind": "date", "value": "2026-12-14T09:30:00.000Z" },
                { "kind": "count", "value": 3, "symbol": "bubble.left" }, { "kind": "symbol", "symbol": "lock.fill", "label": "Locked" },
                { "kind": "progress", "value": 0.5 }, { "kind": "progress" }
              ],
              "actions": [ { "title": "Open", "symbol": "safari", "action": { "verb": "open.url", "url": "https://example.com" } } ],
              "check": { "value": true, "action": { "verb": "callback", "id": "done" } },
              "detail": {
                "kind": "form", "id": "edit", "title": "Edit",
                "fields": [
                  { "kind": "text", "id": "a", "label": "A", "placeholder": "p", "value": "v", "required": true, "disabled": false, "help": "h", "error": "e" },
                  { "kind": "textarea", "id": "b", "label": "B", "value": "" },
                  { "kind": "picker", "id": "c", "label": "C", "value": "x", "options": [ { "value": "x", "title": "X" } ] },
                  { "kind": "segmented", "id": "d", "label": "D", "value": "y", "options": [ { "value": "y", "title": "Y" } ] },
                  { "kind": "toggle", "id": "e", "label": "E", "value": true },
                  { "kind": "date", "id": "f", "label": "F", "value": "2026-12-16" },
                  { "kind": "date", "id": "g", "label": "G", "value": "2026-12-16T09:30:00Z", "time": true }
                ],
                "submit": { "title": "Save", "action": { "verb": "callback", "id": "save" } },
                "cancel": { "title": "Clear" }
              } },
            { "id": "r2", "title": "Detail", "detail": {
              "kind": "detail", "title": "T", "subtitle": "S", "text": "Trace", "monospaced": true, "markdown": true,
              "fields": [ { "label": "When", "value": "2026-12-15T08:00:00.000Z", "format": "date", "role": "info", "monospaced": false } ],
              "actions": [ { "title": "Delete", "style": "destructive", "action": { "verb": "callback", "id": "delete" } } ],
              "sections": [ { "id": "log", "title": "Log", "note": "2 more.", "entries": [
                { "id": "e1", "title": "kim", "icon": { "symbol": "person" }, "badges": [ { "text": "Approved", "role": "success" } ],
                  "date": "2026-12-15T08:00:00.000Z", "text": "**Hi**", "markdown": true, "monospaced": false } ] } ] } },
            { "id": "r3", "title": "Empty", "detail": { "kind": "empty", "symbol": "tray", "title": "No items", "message": "None.",
              "action": { "title": "Clear", "action": { "verb": "refresh" } } } },
            { "id": "r4", "title": "Loading", "detail": { "kind": "loading", "title": "Fetching" } },
            { "id": "r5", "title": "Error", "detail": { "kind": "error", "title": "Failed", "message": "gh: auth", "retry": true } },
            { "id": "r6", "title": "Grid", "detail": { "kind": "grid", "tiles": [
              { "id": "t1", "title": "Tile", "subtitle": "s", "disabled": true, "icon": { "symbol": "folder", "tint": "#B3122E" },
                "badges": [ { "text": "3", "role": "merged" } ], "actions": [ { "title": "Open", "action": { "verb": "panel.open", "panel": "x" } } ] }
            ] } },
            { "id": "r7", "title": "Board", "detail": { "kind": "board", "move": "move-card", "columns": [
              { "id": "todo", "title": "Todo", "tint": "#495057", "limit": 2, "droppable": false, "emptyText": "Nothing", "cards": [
                { "id": "c1", "title": "Card", "subtitle": "#1", "accessories": [ { "kind": "text", "value": "a" } ],
                  "lazyDetail": false, "detail": { "kind": "detail", "text": "Body" } }
              ] }
            ] } }
          ] }
        ]
      }
    }
    """#

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func session(_ tail: String) throws -> Session {
        try decode(Session.self, Self.base + tail + "}")
    }

    // MARK: - View tree

    @Test func everyKindDecodesTypedAndEncodesBackToTheSameJSON() throws {
        let tree = try decode(PanelTree.self, Self.everyKind)
        #expect(try JSONValue.decoded(json(tree)) == JSONValue.decoded(Self.everyKind))
        #expect(!Self.containsUnknown(tree))
        #expect(tree.toolbar?.map(\.kind) == ["segmented", "picker", "search", "toggle", "spacer", "menu", "button", "button"])
        guard case .list(let list) = tree.body else { Issue.record("body \(tree.body.kind)"); return }
        #expect(list.selection == .multi)
        #expect(list.header?.map(\.kind) == ["detail", "form"])
        let row = try #require(list.sections.first?.rows.first)
        #expect(row.accessories == [
            .text("t"), .date("2026-12-14T09:30:00.000Z"), .count(3, symbol: "bubble.left"), .symbol("lock.fill", label: "Locked"),
            .progress(0.5), .progress(nil),
        ])
        #expect(row.actions?.first?.action == PanelVerb(verb: "open.url", arguments: ["url": .string("https://example.com")]))
        #expect(list.sections.first?.rows.compactMap(\.detail?.kind) == ["form", "detail", "empty", "loading", "error", "grid", "board"])
        #expect(try roundTrip(tree) == tree)
    }

    @Test func aSmallTreeIsPinned() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"}}"#)
        #expect(try json(tree) == #"{"body":{"kind":"loading"},"panelAPI":1}"#)
        let empty = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"empty","title":"None","action":{"title":"Go","action":{"verb":"refresh"}}}}"#)
        #expect(try json(empty) == #"{"body":{"action":{"action":{"verb":"refresh"},"title":"Go"},"kind":"empty","title":"None"},"panelAPI":1}"#)
    }

    @Test func anUnknownNodeIsKeptAsAPlaceholderAndItsSiblingsDraw() throws {
        let text = #"{"panelAPI":1,"body":{"kind":"list","header":[{"kind":"chart","series":[1,2]},{"kind":"detail","title":"T"}],"#
            + #""sections":[{"id":"s","rows":[{"id":"r","title":"R","detail":{"kind":"timeline","at":"x"}}]}]}}"#
        let tree = try decode(PanelTree.self, text)
        guard case .list(let list) = tree.body else { Issue.record("body \(tree.body.kind)"); return }
        #expect(list.header?.first == .unknown(kind: "chart", raw: .object(["kind": .string("chart"), "series": .array([.number(1), .number(2)])])))
        #expect(list.header?.last?.kind == "detail")
        #expect(list.sections.first?.rows.first?.detail?.kind == "timeline")
        #expect(try JSONValue.decoded(json(tree)) == JSONValue.decoded(text))
    }

    @Test func aKnownNodeThatIsMalformedIsAPlaceholderNotAFailure() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"list","sections":7}}"#)
        #expect(tree.body == .unknown(kind: "list", raw: .object(["kind": .string("list"), "sections": .number(7)])))
        let kindless = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"title":"T"}}"#)
        #expect(kindless.body.kind == "")
    }

    @Test func aSpacerHasNoFieldsAndEncodesAsItsKindAlone() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"toolbar":[{"kind":"spacer","id":"x","width":4}],"body":{"kind":"loading"}}"#)
        #expect(tree.toolbar == [.spacer])
        #expect(try json(tree) == #"{"body":{"kind":"loading"},"panelAPI":1,"toolbar":[{"kind":"spacer"}]}"#)
    }

    /// #1656: a menu holds pickers, toggles and buttons; anything else, a menu in a menu too, is a kept placeholder.
    @Test func aMenuHoldsOnlyPickersTogglesAndButtons() throws {
        let text = #"""
        {"body":{"kind":"loading"},"panelAPI":1,"toolbar":[{"id":"m","items":[{"id":"q","kind":"search"},{"kind":"spacer"},{"id":"s","kind":"segmented","options":[]},{"id":"n","items":[{"id":"t","kind":"toggle","title":"T","value":true}],"kind":"menu","title":"N"},{"id":"t","kind":"toggle","title":"T","value":true},{"id":"x","kind":"toggle"}],"kind":"menu","title":"M"}]}
        """#
        let tree = try decode(PanelTree.self, text)
        guard case .menu(let menu)? = tree.toolbar?.first else { Issue.record("toolbar \(String(describing: tree.toolbar))"); return }
        let known = menu.items.map { if case .unknown = $0 { false } else { true } }
        #expect(known == [false, false, false, false, true, false])
        #expect(menu.items.map(\.kind) == ["search", "spacer", "segmented", "menu", "toggle", "toggle"])
        #expect(try json(tree) == text)
        #expect(tree.toolbarItems.count == 7 && tree.toolbarButtons.isEmpty)
    }

    @Test func aMenusMalformedFieldsReadNilAndOneWithoutATitleIsAPlaceholder() throws {
        let tree = try decode(PanelTree.self, #"""
        {"panelAPI":1,"body":{"kind":"loading"},"toolbar":[{"kind":"menu","id":"m","title":"M","symbol":3,"items":"x"},{"kind":"menu","id":"n"},
          {"kind":"picker","id":"p","default":4,"prominent":"yes","options":[{"value":"a","title":"A","section":1,"shortTitle":[]}]},
          {"kind":"toggle","id":"t","title":"T","default":"no"}]}
        """#)
        guard case .menu(let menu)? = tree.toolbar?[0], case .unknown? = tree.toolbar?[1], case .picker(let picker)? = tree.toolbar?[2],
              case .toggle(let toggle)? = tree.toolbar?[3] else { Issue.record("toolbar \(String(describing: tree.toolbar))"); return }
        #expect(menu.symbol == nil && menu.items.isEmpty)
        #expect(picker.default == nil && picker.prominent == nil && picker.options == [PanelOption(value: "a", title: "A")])
        #expect(toggle.default == nil && !toggle.value)
        let on = try decode(PanelToggle.self, #"{"id":"t","title":"T","default":true}"#)
        #expect(on.value, "without a value it shows its default")
    }

    @Test func unknownToolbarItemsFieldsAndAccessoriesAreKept() throws {
        let tree = try decode(PanelTree.self, #"""
        {"panelAPI":1,"toolbar":[{"kind":"slider","id":"z"},{"kind":"search","id":"q"},{"kind":"toggle","title":"no id"}],
         "body":{"kind":"form","id":"f","fields":[{"kind":"color","id":"c"},{"kind":"text","id":"t","label":"T"}],
                 "submit":{"title":"Go","action":{"verb":"callback","id":"go"}}}}
        """#)
        #expect(tree.toolbar?.map(\.kind) == ["slider", "search", "toggle"])
        if case .unknown = tree.toolbar?[2] {} else { Issue.record("a toggle without an id is a placeholder") }
        guard case .form(let form) = tree.body else { Issue.record("body \(tree.body.kind)"); return }
        guard case .unknown(let kind, _) = form.fields.first, case .input(let input) = form.fields.last else {
            Issue.record("fields \(form.fields)"); return
        }
        #expect(kind == "color")
        #expect(input.kind == .text && input.id == "t")
        let row = try decode(PanelRow.self, #"{"id":"r","title":"R","accessories":[{"kind":"meter","value":2},{"kind":"symbol","symbol":"x"},{"kind":"text","value":"a"}]}"#)
        #expect(row.accessories?.count == 3)
        if case .unknown(let kind, _) = row.accessories?[0] { #expect(kind == "meter") } else { Issue.record("meter") }
        if case .unknown(let kind, _) = row.accessories?[1] { #expect(kind == "symbol") } else { Issue.record("a symbol needs a label") }
        #expect(row.accessories?[2] == .text("a"))
    }

    @Test func badEntriesAndOptionalFieldsAreDroppedNotFatal() throws {
        let row = try decode(PanelRow.self, #"""
        {"id":"r","title":"R","subtitle":7,"icon":{"symbol":"x","role":"loud","tint":"red"},
         "badges":[{"text":"ok","role":"success","tint":"#abcdef"},{"role":"info"},{"text":"t","tint":"#12345"},{"text":"w","role":"loud"}],
         "actions":[{"title":"No verb","action":{}},{"title":"Go","style":"shiny","action":{"verb":"refresh"}},{"action":{"verb":"refresh"}}],
         "check":{"value":"yes"},"lazyDetail":"no","accessories":[{"kind":"progress","value":4}]}
        """#)
        #expect(row.subtitle == nil)
        #expect(row.icon?.role == nil && row.icon?.tint == nil && row.icon?.symbol == "x")
        #expect(row.badges?.map(\.text) == ["ok", "t", "w"])
        #expect(row.badges?.first?.tint == "#ABCDEF")
        #expect(row.badges?[1].tint == nil)
        #expect(row.badges?[2].role == nil)
        #expect(row.actions?.map(\.title) == ["Go"])
        #expect(row.actions?.first?.style == nil)
        #expect(row.check == nil && row.lazyDetail == nil)
        #expect(row.accessories == [.progress(1)])
        let section = try decode(PanelSection.self, #"{"id":"s","rows":[{"id":"a"},{"id":"b","title":"B"},7]}"#)
        #expect(section.rows.map(\.id) == ["b"])
        let column = try decode(PanelColumn.self, ##"{"id":"c","title":"C","tint":"#FFF","limit":"two","cards":[{"id":"x","title":"X"},{"title":"no id"}]}"##)
        #expect(column.tint == nil && column.limit == nil && column.cards.map(\.id) == ["x"])
    }

    /// A card's detail (234, #1566) reads as a row's: an unknown kind or no node at all is a placeholder, a malformed flag nil.
    @Test func aCardsDetailIsLossyAndAnUnknownKindIsAPlaceholder() throws {
        let bad = try decode(PanelTile.self, #"{"id":"c","title":"C","detail":7,"lazyDetail":"yes"}"#)
        #expect(bad.detail == .unknown(kind: "", raw: .number(7)) && bad.lazyDetail == nil)
        let unknown = #"{"detail":{"kind":"timeline"},"id":"c","lazyDetail":true,"title":"C"}"#
        #expect(try json(decode(PanelTile.self, unknown)) == unknown)
    }

    @Test func formValuesFollowTheirKind() throws {
        let toggle = try decode(PanelInput.self, #"{"kind":"toggle","id":"t","label":"T","value":"yes"}"#)
        #expect(toggle.value == nil)
        let on = try decode(PanelInput.self, #"{"kind":"toggle","id":"t","label":"T","value":true}"#)
        #expect(on.value == .bool(true))
        let text = try decode(PanelInput.self, #"{"kind":"text","id":"t","label":"T","value":3}"#)
        #expect(text.value == nil)
        #expect(throws: DecodingError.self) { try decode(PanelInput.self, #"{"kind":"color","id":"c","label":"C"}"#) }
        #expect(try json(on) == #"{"id":"t","kind":"toggle","label":"T","value":true}"#)
    }

    @Test func aDateFieldKeepsItsValueAsWrittenAndItsTimeFlag() throws {
        let day = try decode(PanelInput.self, #"{"kind":"date","id":"d","label":"Due","value":"2026-12-16"}"#)
        #expect(day.kind == .date && day.value == .string("2026-12-16") && day.time == nil)
        let stamp = try decode(PanelInput.self, #"{"kind":"date","id":"d","label":"At","value":"2026-12-16T09:30:00Z","time":true}"#)
        #expect(stamp.time == true)
        #expect(try json(stamp) == #"{"id":"d","kind":"date","label":"At","time":true,"value":"2026-12-16T09:30:00Z"}"#)
        let bad = try decode(PanelInput.self, #"{"kind":"date","id":"d","label":"D","value":false,"time":"yes"}"#)
        #expect(bad.value == nil && bad.time == nil)
    }

    @Test func aButtonMayOpenAFormInsteadOfRunningAVerb() throws {
        let form = #"{"id":"f","fields":[],"submit":{"title":"Go","action":{"verb":"callback","id":"f"}}}"#
        let sheet = try decode(PanelAction.self, #"{"title":"New","form":\#(form)}"#)
        #expect(sheet.action == nil && sheet.form?.id == "f")
        #expect(try json(sheet) == #"{"form":{"fields":[],"id":"f","submit":{"action":{"id":"f","verb":"callback"},"title":"Go"}},"title":"New"}"#)
        #expect(try roundTrip(sheet) == sheet)
        // Neither a verb nor a form: not a button.
        #expect(throws: DecodingError.self) { try decode(PanelAction.self, #"{"title":"New"}"#) }
        // A malformed form doesn't excuse the missing verb.
        #expect(throws: DecodingError.self) { try decode(PanelAction.self, #"{"title":"New","form":{"id":"f"}}"#) }
        // Both: the form opens, the verb is kept.
        let both = try decode(PanelAction.self, #"{"title":"New","action":{"verb":"refresh"},"form":\#(form)}"#)
        #expect(both.action == PanelVerb(verb: "refresh") && both.form != nil)
    }

    @Test func aFormWhoseSubmitOnlyOpensAFormIsAPlaceholder() throws {
        let node = try decode(PanelNode.self, #"{"kind":"form","id":"f","fields":[],"submit":{"title":"Go","form":{"id":"g","fields":[],"submit":{"title":"Go","action":{"verb":"refresh"}}}}}"#)
        #expect(node.kind == "form")
        guard case .unknown = node else { Issue.record("decoded \(node)"); return }
    }

    @Test func aTreeNeedsItsAPIVersionAndABody() throws {
        #expect(throws: DecodingError.self) { try decode(PanelTree.self, #"{"body":{"kind":"loading"}}"#) }
        #expect(throws: DecodingError.self) { try decode(PanelTree.self, #"{"panelAPI":1}"#) }
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"badge":{"role":"error"},"toolbar":{},"body":{"kind":"loading"}}"#)
        #expect(tree.badge == nil && tree.toolbar == nil)
    }

    @Test func aVerbKeepsItsArgumentsAndNeedsAName() throws {
        let verb = try decode(PanelVerb.self, #"{"verb":"open.file","path":"a.swift","line":3}"#)
        #expect(verb == PanelVerb(verb: "open.file", arguments: ["path": .string("a.swift"), "line": .number(3)]))
        #expect(try json(verb) == #"{"line":3,"path":"a.swift","verb":"open.file"}"#)
        #expect(throws: DecodingError.self) { try decode(PanelVerb.self, #"{"verb":""}"#) }
        #expect(throws: DecodingError.self) { try decode(PanelVerb.self, #"{"verb":7}"#) }
        #expect(throws: DecodingError.self) { try decode(PanelVerb.self, #"{"url":"x"}"#) }
    }

    @Test func panelDatesParseWithOrWithoutFractions() {
        #expect(PanelDate.parse("2026-12-14T09:30:00.000Z") == Date(timeIntervalSince1970: 1_797_240_600))
        #expect(PanelDate.parse("2026-12-14T09:30:00Z") == Date(timeIntervalSince1970: 1_797_240_600))
        #expect(PanelDate.parse("yesterday") == nil)
    }

    // MARK: - Tabs

    @Test func thePanelSurfaceIsPinnedAndABadIDStaysUnknown() throws {
        #expect(try json(Surface.panel(Self.tab)) == #"{"id":"h:pn1","kind":"panel"}"#)
        #expect(try decode(Surface.self, #"{"id":"h:pn1","kind":"panel"}"#) == .panel(Self.tab))
        #expect(Surface.panel(Self.tab).id == "panel:h:pn1")
        #expect(try decode(Surface.self, #"{"kind":"panel","id":"nohost"}"#) == .unknown(kind: "panel", id: "nohost"))
    }

    @Test func panelTabsArePinnedAndHostileEntriesDropped() throws {
        #expect(try session("").panelTabs == nil)
        #expect(try session(#","panelTabs":7"#).panelTabs == nil)
        #expect(try session(#","panelTabs":[]"#).panelTabs == nil)
        let tail = #","panelTabs":[{"id":"h:pn1","panel":"prs","props":{"repo":"a"},"state":{"scope":"mine"}},{"id":"h:pn1","panel":"other"},"#
            + #"{"id":"h:pn2","panel":""},{"id":"nohost","panel":"x"},{"id":"h:pn3"},{"id":"h:pn4","panel":"b","props":7,"state":"x"}]"#
        let decoded = try session(tail)
        #expect(decoded.panelTabs == [
            PanelTab(id: Self.tab, panel: "prs", props: ["repo": .string("a")], state: ["scope": .string("mine")]),
            PanelTab(id: PanelTabID(host: Self.host, local: "pn4"), panel: "b"),
        ])
        #expect(try roundTrip(decoded) == decoded)
        #expect(try json(PanelTab(id: Self.tab, panel: "prs")) == #"{"id":"h:pn1","panel":"prs"}"#)
    }

    @Test func reconcilingDropsThePanelSurfaceOfAGoneTab() throws {
        var old = try session(#","panelTabs":[{"id":"h:pn1","panel":"prs"}]"#)
        var layout = old.effectiveLayout
        layout.main.append(.panel(Self.tab))
        old.layout = layout
        var new = old
        new.panelTabs = nil
        #expect(layout.reconciled(from: old, to: new).region(of: .panel(Self.tab)) == nil)
        #expect(layout.reconciled(from: old, to: old).region(of: .panel(Self.tab)) == .main)
    }

    @Test func panelTabsOpenInMainAndJoinTheirSiblings() {
        let other = PanelTabID(host: Self.host, local: "pn2")
        #expect(SessionLayout().openingRegion(for: .panel(Self.tab)) == .main)
        #expect(SessionLayout(side: [.panel(other)]).openingRegion(for: .panel(Self.tab)) == .side)
        #expect(SessionLayout(side: [.panel(other)]).openingRegion(for: .panel(Self.tab), named: .bottom) == .bottom)
    }

    @Test func stateAndPropsFitACap() {
        #expect(PanelTab.fits(["q": .string("x")]))
        #expect(!PanelTab.fits(["q": .string(String(repeating: "x", count: PanelTab.maxJSONBytes))]))
    }

    // MARK: - Requests, answers, event

    @Test func panelRequestsArePinned() throws {
        let open = Envelope.request(id: 1, .panelOpen(PanelOpenParams(sessionID: Self.session, panel: "prs", props: ["n": .number(1)], region: .side)))
        #expect(try json(open) == #"{"id":1,"method":"panel.open","params":{"panel":"prs","props":{"n":1},"region":"side","sessionID":"h:s"},"type":"req"}"#)
        let state = Envelope.request(id: 2, .panelSetState(PanelSetStateParams(sessionID: Self.session, tabID: Self.tab, state: ["q": .string("a")])))
        #expect(try json(state) == #"{"id":2,"method":"panel.setState","params":{"sessionID":"h:s","state":{"q":"a"},"tabID":"h:pn1"},"type":"req"}"#)
        let view = Envelope.request(id: 3, .panelView(PanelTabTarget(sessionID: Self.session, tabID: Self.tab)))
        #expect(try json(view) == #"{"id":3,"method":"panel.view","params":{"sessionID":"h:s","tabID":"h:pn1"},"type":"req"}"#)
        let act = Envelope.request(id: 4, .panelAct(PanelActParams(
            sessionID: Self.session, tabID: Self.tab, input: .action(PanelVerb(verb: "callback", arguments: ["id": .string("go")]), rows: ["r1"]))))
        #expect(try json(act) == #"{"id":4,"method":"panel.act","params":{"input":{"action":{"id":"go","verb":"callback"},"kind":"action","rows":["r1"]},"sessionID":"h:s","tabID":"h:pn1"},"type":"req"}"#)
        for envelope in [open, state, view, act] { #expect(try roundTrip(envelope) == envelope) }
    }

    @Test func everyUserInputIsPinnedAndAnUnknownOneFails() throws {
        let verb = PanelVerb(verb: "callback", arguments: ["id": .string("x")])
        let inputs: [(PanelUserInput, String)] = [
            (.action(verb, rows: nil), #"{"action":{"id":"x","verb":"callback"},"kind":"action"}"#),
            (.submit(form: "f", action: verb, values: ["a": .string("b"), "t": .bool(true)]),
             #"{"action":{"id":"x","verb":"callback"},"form":"f","kind":"submit","values":{"a":"b","t":true}}"#),
            (.check(row: "r", value: false, action: verb), #"{"action":{"id":"x","verb":"callback"},"kind":"check","row":"r","value":false}"#),
            (.move(PanelMove(callback: "move-card", card: "c", from: "todo", to: "done", index: 0)),
             #"{"kind":"move","move":{"callback":"move-card","card":"c","from":"todo","index":0,"to":"done"}}"#),
            (.detail(row: "r"), #"{"kind":"detail","row":"r"}"#),
            (.reloadDetail(row: "r"), #"{"kind":"reloadDetail","row":"r"}"#),
            (.link(url: "https://a.b/c"), #"{"kind":"link","url":"https://a.b/c"}"#),
        ]
        for (input, pinned) in inputs {
            #expect(try json(input) == pinned)
            #expect(try roundTrip(input) == input)
        }
        #expect(throws: DecodingError.self) { try decode(PanelUserInput.self, #"{"kind":"drag","row":"r"}"#) }
        #expect(throws: DecodingError.self) { try decode(PanelUserInput.self, #"{"kind":"link"}"#) }
        #expect(throws: DecodingError.self) { try decode(PanelUserInput.self, #"{"kind":"check","row":"r","value":true}"#) }
    }

    @Test func panelAnswersAndTheViewEventArePinned() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"}}"#)
        let at = Date(timeIntervalSince1970: 0)
        let view = PanelView(
            sessionID: Self.session, tabID: Self.tab, tree: tree, running: true,
            error: PanelRunError(message: "exit 1", stderr: "boom", exitCode: 1, at: at), updatedAt: at)
        let answer = Envelope.response(id: 5, .panelView(view))
        #expect(try json(answer) == #"{"id":5,"ok":true,"result":{"kind":"panelView","value":{"error":{"at":"1970-01-01T00:00:00.000Z","exitCode":1,"message":"exit 1","stderr":"boom"},"running":true,"sessionID":"h:s","tabID":"h:pn1","tree":{"body":{"kind":"loading"},"panelAPI":1},"updatedAt":"1970-01-01T00:00:00.000Z"}},"type":"res"}"#)
        let opened = Envelope.response(id: 6, .panelTab(PanelTab(id: Self.tab, panel: "prs")))
        #expect(try json(opened) == #"{"id":6,"ok":true,"result":{"kind":"panelTab","value":{"id":"h:pn1","panel":"prs"}},"type":"res"}"#)
        let event = Envelope.event(SequencedEvent(seq: 9, event: .panelView(PanelView(sessionID: Self.session, tabID: Self.tab))))
        #expect(try json(event) == #"{"event":"panel.view","payload":{"running":false,"sessionID":"h:s","tabID":"h:pn1"},"seq":9,"type":"evt"}"#)
        for envelope in [answer, opened, event] { #expect(try roundTrip(envelope) == envelope) }
    }

    @Test func aViewWithAGarbledTreeOrErrorStillDecodes() throws {
        let view = try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:pn1","tree":{"body":{}},"error":{"message":1},"running":"y","updatedAt":3}"#)
        #expect(view == PanelView(sessionID: Self.session, tabID: Self.tab))
    }

    @Test func panelErrorCodesRoundTrip() throws {
        for code in [ProtocolError.Code.panelNotFound, .panelUntrusted] {
            #expect(try decode(ProtocolError.Code.self, "\"\(code.rawValue)\"") == code)
        }
    }

    static func containsUnknown(_ tree: PanelTree) -> Bool {
        let toolbar = (tree.toolbar ?? []).contains { if case .unknown = $0 { true } else { false } }
        return toolbar || containsUnknown(tree.body)
    }

    /// #1661: a bad entry is dropped, a bad optional field reads nil, and sections that are no list leave the detail whole.
    @Test func malformedDetailSectionsNeverCostTheDetail() throws {
        let detail = try decode(PanelDetail.self, #"""
        {"text":"t","sections":[{"title":"no id"},7,{"id":"s","note":3,"entries":[{"id":"e"},{"title":"no id"},
          {"id":"ok","title":"kim","date":5,"markdown":"yes","badges":[{"text":"a"},{}],"later":1}]},{"id":"bare"}]}
        """#)
        let sections = try #require(detail.sections)
        #expect(sections.map(\.id) == ["s", "bare"] && sections[0].note == nil && sections[1].entries.isEmpty)
        let entry = try #require(sections[0].entries.first)
        #expect(sections[0].entries.count == 1 && entry.title == "kim" && entry.date == nil && entry.markdown == nil)
        #expect(entry.badges?.map(\.text) == ["a"])
        let bad = try decode(PanelDetail.self, #"{"text":"t","sections":{"id":"s"}}"#)
        #expect(bad.sections == nil && bad.text == "t")
    }

    static func containsUnknown(_ node: PanelNode) -> Bool {
        switch node {
        case .unknown: return true
        case .table(let table):
            return containsUnknown(.list(table.list))
        case .list(let list):
            return (list.header ?? []).contains(where: containsUnknown) || list.sections.flatMap(\.rows).contains { row in
                (row.detail.map(containsUnknown) ?? false) || (row.accessories ?? []).contains { if case .unknown = $0 { true } else { false } }
            }
        case .form(let form):
            return form.fields.contains { if case .unknown = $0 { true } else { false } }
        case .board(let board):
            return board.columns.flatMap(\.cards).contains { card in
                (card.accessories ?? []).contains { if case .unknown = $0 { true } else { false } }
            }
        case .detail, .grid, .empty, .loading, .error:
            return false
        }
    }
}

extension JSONValue {
    /// `text` as JSON, for comparing two encodings regardless of key order and spacing.
    static func decoded(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}
