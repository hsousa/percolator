#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A row, tile or card at rest is one drawing (#1673): it looks as its views do, and what a drawing can't show draws as views.
@MainActor @Suite(.timeLimit(.minutes(2))) struct PanelDrawnContentTests {
    private typealias Marks = PanelActMarksTests

    private static let long = "The window loses its place when a long download is still running in the background of the app"
    private static let badges = [
        "", ##","badges":[{"text":"bug","tint":"#FF3B30"}]"##,
        ##","badges":[{"text":"area:mac","tint":"#0E8A16"},{"text":"Priority: High","role":"warning"},{"text":"one"},{"text":"two","role":"error"},{"text":"three"},{"text":"four"},{"text":"five"}]"##,
        #","badges":[{"text":"\#(long + long)"}]"#
    ]
    private static let accessories = [
        "", #","accessories":[{"kind":"text","value":"\#(long)"},{"kind":"date","value":"2026-01-01T00:00:00Z"}]"#,
        #","accessories":[{"kind":"count","value":12,"symbol":"bubble.right"},{"kind":"symbol","symbol":"person","label":"Mine"},{"kind":"count","value":3}]"#
    ]
    private static let icons = ["", ##","icon":{"symbol":"circle.dotted","tint":"#1A7F37"}"##, #","icon":{"symbol":"exclamationmark.triangle.fill"}"#]

    private func runner(acts: [String: PanelActState] = [:]) async -> PanelActionRunner {
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.acts = acts
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        _ = await waitUntil { model.view != nil }
        return PanelActionRunner(model: model)
    }

    /// Items over every value of each part, a fifth of the combinations.
    private func items<Item: Decodable>(_ type: Item.Type) throws -> [(name: String, item: Item)] {
        var items: [(String, Item)] = []
        for title in ["Fix", Self.long + Self.long] {
            for subtitle in ["", ##","subtitle":"#12 opened by someone""##, #","subtitle":"\#(Self.long)""#] {
                for (b, badges) in Self.badges.enumerated() {
                    for (a, accessories) in Self.accessories.enumerated() {
                        for (i, icon) in Self.icons.enumerated() {
                            let json = #"{"id":"r","title":"\#(title)"\#(subtitle)\#(badges)\#(accessories)\#(icon)}"#
                            items.append(("title \(title.count) subtitle \(subtitle.count) badges \(b) accessories \(a) icon \(i)", try PanelPresentationTests.decode(type, json)))
                        }
                    }
                }
            }
        }
        return stride(from: 0, to: items.count, by: 5).map { items[$0] }
    }

    private struct Difference { var size = false, share = 0.0 }

    private func image(_ view: some View, width: CGFloat, scale: CGFloat, scheme: ColorScheme, draws: Bool) throws -> CGImage {
        let renderer = ImageRenderer(content: view
            .environment(\.panelDraws, draws).environment(\.panelGeometry, .mac).environment(\.panelRowRoom, PanelRowRoom(width: width, geometry: .mac))
            .environment(\.colorScheme, scheme).environment(\.panelNow, Date(timeIntervalSince1970: 1_800_000_000))
            .frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(scheme == .dark ? Color.black : .white))
        renderer.scale = scale
        return try #require(renderer.cgImage)
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    /// Pixels clearly another colour in `drawn` than in `views`.
    private func difference(_ view: some View, width: CGFloat, scale: CGFloat, scheme: ColorScheme, name: String) throws -> Difference {
        let views = try image(view, width: width, scale: scale, scheme: scheme, draws: false)
        let drawn = try image(view, width: width, scale: scale, scheme: scheme, draws: true)
        guard views.width == drawn.width, views.height == drawn.height else { return Difference(size: true) }
        let (a, b) = (try pixels(views), try pixels(drawn))
        var other = 0
        for index in stride(from: 0, to: a.count, by: 4) where (0 ..< 3).contains(where: { abs(Int(a[index + $0]) - Int(b[index + $0])) > 48 }) {
            other += 1
        }
        let found = Difference(share: Double(other) / Double(a.count / 4))
        if found.share >= 0.005, let folder = ProcessInfo.processInfo.environment["PANEL_DIFF"] {
            for (kind, image) in [("views", views), ("drawn", drawn)] {
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: URL(filePath: "\(folder)/\(name) \(Int(width)) \(scale) \(scheme) \(kind).png"))
            }
        }
        return found
    }

    private func check(_ kind: String, _ name: String, _ view: some View, width: CGFloat, scale: CGFloat, scheme: ColorScheme) throws {
        let found = try difference(view, width: width, scale: scale, scheme: scheme, name: "\(kind) \(name)")
        #expect(!found.size, "\(kind) \(name) \(width) \(scale): another size")
        // Text on another part of a pixel, more of the picture at 1x; one whole pixel off is several times this.
        #expect(found.share < (scale == 1 ? 0.01 : 0.005), "\(kind) \(name) \(width) \(scale): \(found.share)")
    }

    @Test(arguments: [(640.0, 2.0, ColorScheme.light), (640, 1, .dark), (380, 1, .dark), (400, 2, .light), (500, 2, .light)]) func aDrawnRowLooksAsItsViews(width: Double, scale: Double, scheme: ColorScheme) async throws {
        let runner = await runner()
        for (name, row) in try items(PanelRow.self) {
            try check("row", name, PanelRowView(row: row, runner: runner, selected: false), width: width, scale: scale, scheme: scheme)
            await Task.yield()
        }
        await runner.model.stop()
    }

    @Test(arguments: [(900.0, 2.0, ColorScheme.light), (900, 1, .dark), (560, 2, .light)])
    func aDrawnTableRowLooksAsItsViews(width: Double, scale: Double, scheme: ColorScheme) async throws {
        let runner = await runner()
        let cells = [
            ##""a":{"badges":[{"text":"In progress","tint":"#9A6700"}]},"b":{"value":{"kind":"date","value":"2026-01-01T00:00:00Z"}},"c":{"value":{"kind":"count","value":12,"symbol":"bubble.left"}}"##,
            #""a":{"value":{"kind":"text","value":"\#(Self.long)"}},"c":{"badges":[{"text":"area:mac"},{"text":"area:daemon","role":"error"},{"text":"three"},{"text":"four"}]}"#,
            #""a":{"value":{"kind":"symbol","symbol":"bolt.fill","label":"On"},"badges":[{"text":"one"},{"text":"two"}]},"b":{"value":{"kind":"text","value":"ptr-04"},"action":{"title":"Show","action":{"verb":"refresh"}}},"c":{"action":{"title":"Off","disabled":true,"action":{"verb":"refresh"}}}"#,
        ]
        let table = try PanelPresentationTests.decode(PanelTable.self, #"{"id":"t","columns":[{"id":"a","title":"A"},{"id":"b","title":"B"},{"id":"c","title":"C","width":"medium"}],"sections":[]}"#)
        let layout = PanelTableLook.layout(of: table, saved: nil, own: ["a": 140, "b": 84, "c": 160], geometry: .mac)
        for title in ["Fix", Self.long] {
            for more in ["", ##","subtitle":"#12""##, ##","subtitle":"#12 opened by someone","icon":{"symbol":"circle","role":"success"}"##, #","disabled":true"#] {
                for (index, cells) in cells.enumerated() {
                    let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"\#(title)"\#(more),"cells":{\#(cells)}}"#)
                    try check("table", "title \(title.count) \(more) cells \(index)", PanelTableRowView(row: row, columns: layout, runner: runner, selected: false), width: width, scale: scale, scheme: scheme)
                }
            }
        }
        await runner.model.stop()
    }

    @Test(arguments: [
        (PanelTileView.Style.tile, 260.0, 2.0, ColorScheme.light), (.tile, 187, 1, .dark), (.tile, 183, 2, .light), (.card, 280, 2, .light), (.card, 280, 1, .dark),
    ])
    func aDrawnTileLooksAsItsViews(style: PanelTileView.Style, width: Double, scale: Double, scheme: ColorScheme) async throws {
        let runner = await runner()
        for (name, tile) in try items(PanelTile.self) {
            try check("\(style)", name, PanelTileView(tile: tile, style: style, selected: false, runner: runner), width: width, scale: scale, scheme: scheme)
            await Task.yield()
        }
        await runner.model.stop()
    }

    private struct Element: Equatable { var role, label, value, id: String?, actions: [String], help: String? }

    /// What accessibility finds in `view` (a drawing it can't read leaves the item out of the tree).
    private func elements(_ view: some View, draws: Bool) async -> [Element] {
        // SwiftUI builds its tree only while something reads it.
        let read = { (on: Bool) in
            _ = NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber, with: "AXEnhancedUserInterface")
        }
        read(true)
        defer { read(false) }
        let window = TestWindow(width: 640, height: 200)
        let host = NSHostingView(rootView: view.environment(\.panelDraws, draws).environment(\.panelRowRoom, PanelRowRoom(width: 640, geometry: .mac)).environment(\.panelGeometry, .mac).frame(width: 640))
        window.contentView = host
        window.show()
        await runMainLoop(for: 0.1)
        // SwiftUI's nodes answer the selectors without declaring the protocol.
        func all(_ object: Any) -> [Element] {
            guard let node = object as? NSObject else { return [] }
            func read(_ name: String) -> Any? {
                let selector = NSSelectorFromString(name)
                return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
            }
            func text(_ name: String) -> String? { read(name) as? String }
            let id = text("accessibilityIdentifier")
            let own = id?.hasPrefix("panel-") == true ? [Element(
                role: text("accessibilityRole"), label: text("accessibilityLabel"), value: text("accessibilityValue"), id: id,
                actions: (read("accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).map(\.name), help: text("accessibilityHelp"))] : []
            return own + (read("accessibilityChildren") as? [Any] ?? []).flatMap(all)
        }
        let found = all(host)
        window.close()
        return found
    }

    @Test func accessibilityReadsADrawnItemAsItsViews() async throws {
        let runner = await runner()
        let rest = ##","subtitle":"#12","badges":[{"text":"bug"}],"accessories":[{"kind":"count","value":3}],"icon":{"symbol":"circle"},"actions":[{"title":"Open","action":{"verb":"refresh"}}]}"##
        for rest in ["}", rest] {
            let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"Fix""# + rest), tile = try PanelPresentationTests.decode(PanelTile.self, #"{"id":"t","title":"Fix""# + rest)
            let cells = #","cells":{"s":{"badges":[{"text":"Todo"}]},"go":{"action":{"title":"Start","action":{"verb":"refresh"}}}}"# + rest
            let inTable = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"Fix""# + cells)
            let table = try PanelPresentationTests.decode(PanelTable.self, #"{"id":"t","columns":[{"id":"s","title":"Status"},{"id":"go","title":"Session"}],"sections":[]}"#)
            let layout = PanelTableLook.layout(of: table, saved: nil, own: [:], geometry: .mac)
            let tableRow = PanelTableRowView(row: inTable, columns: layout, runner: runner, selected: false)
            let read = await elements(tableRow, draws: true)
            let live = await elements(tableRow, draws: false)
            #expect(read == live, "\(read) \(live)")
            #expect(read.first?.label?.hasSuffix("Status: Todo, Session: Start") == true && read.first?.actions == (rest == "}" ? ["Start"] : ["Start", "Open"]), "\(read)")
            #expect(read.first?.role != "AXButton", "a press runs no cell's link")
            let views: [(String, AnyView)] = [
                ("panel-row-r", AnyView(PanelRowView(row: row, runner: runner, selected: false))),
                ("panel-tile-t", AnyView(PanelTileView(tile: tile, style: .tile, selected: false, runner: runner))),
                ("panel-card-t", AnyView(PanelTileView(tile: tile, style: .card, selected: false, runner: runner))),
            ]
            for (id, view) in views {
                var live = await elements(view, draws: false)
                let drawn = await elements(view, draws: true)
                #expect(live.map(\.id) == [id])
                #expect(live.first?.actions.isEmpty == (rest == "}"))
                #expect(live.first?.help?.hasPrefix("Fix") == true)
                // The views say it once more for each of their texts.
                if !live.isEmpty { live[0].help = "Fix" }
                #expect(drawn == live, "\(id)")
            }
        }
        await runner.model.stop()
    }

    /// The comparisons above mean nothing of an item that never draws.
    @Test func mostOfThemDraw() throws {
        let rows = try items(PanelRow.self), tiles = try items(PanelTile.self)
        #expect(rows.filter { PanelDrawn.draws($0.item) }.count > rows.count / 2)
        let narrow = PanelRowRoom(width: 400, geometry: .mac)
        #expect(rows.filter { PanelDrawn.draws(stacked: $0.item, depth: 0, in: narrow, geometry: .mac) }.count > rows.count / 3)
        #expect(tiles.filter { PanelDrawn.draws(tile: $0.item) }.count > tiles.count / 2)
        #expect(tiles.filter { PanelDrawn.draws(card: $0.item) }.count > tiles.count / 4)
    }

    @Test(arguments: ["Fix the list", "Correção: ação “rápida” – já…", "", nil]) func latinTextDraws(text: String?) {
        #expect(PanelDrawn.draws(text))
    }

    /// Taller lines (fallback fonts, line breaks) would not fit the drawn height.
    @Test(arguments: ["修正", "Fix 🎉", "one\ntwo", "a\tb", "ไทย", "e\u{301}"]) func otherTextDrawsAsViews(text: String) throws {
        #expect(!PanelDrawn.draws(text))
        let json = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        for part in [#""title":\#(json)"#, #""title":"a","subtitle":\#(json)"#, #""title":"a","badges":[{"text":\#(json)}]"#] {
            #expect(!PanelDrawn.draws(try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r",\#(part)}"#)), "\(part)")
            #expect(!PanelDrawn.draws(tile: try PanelPresentationTests.decode(PanelTile.self, #"{"id":"r",\#(part)}"#)), "\(part)")
        }
        let card = try PanelPresentationTests.decode(PanelTile.self, #"{"id":"r","title":\#(json)}"#)
        #expect(PanelDrawn.draws(card: card), "a card's title is a view")
    }

    @Test(arguments: [#"{"kind":"progress","value":0.5}"#, #"{"kind":"progress"}"#, #"{"kind":"somethingNew"}"#])
    func aMovingOrUnknownAccessoryDrawsAsViews(accessory: String) throws {
        #expect(!PanelDrawn.draws(try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"a","subtitle":"b","accessories":[\#(accessory)]}"#)))
    }

    @Test func aCardsTextAccessoryBesideBadgesDrawsAsViews() throws {
        func card(_ rest: String) throws -> PanelTile { try PanelPresentationTests.decode(PanelTile.self, #"{"id":"r","title":"a"\#(rest)}"#) }
        let badges = #","badges":[{"text":"bug"}]"#
        #expect(!PanelDrawn.draws(card: try card(badges + #","accessories":[{"kind":"text","value":"someone"}]"#)))
        #expect(PanelDrawn.draws(card: try card(#","accessories":[{"kind":"text","value":"someone"}]"#)))
        #expect(!PanelDrawn.draws(card: try card(#","accessories":[{"kind":"text","value":"a"},{"kind":"text","value":"b"},{"kind":"text","value":"c"}]"#)))
        #expect(PanelDrawn.draws(card: try card(badges + #","accessories":[{"kind":"count","value":3}]"#)))
    }

    @Test func aRowsSeveralTextAccessoriesDrawAsViews() throws {
        func row(_ texts: Int) throws -> PanelRow {
            let accessories = Array(repeating: #"{"kind":"text","value":"\#(Self.long)"}"#, count: texts).joined(separator: ",")
            return try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"a","subtitle":"b","accessories":[\#(accessories)]}"#)
        }
        #expect(PanelDrawn.draws(try row(1)))
        #expect(!PanelDrawn.draws(try row(2)), "they shorten to the room they get")
    }

    /// A narrow row is as tall as its width says once it has a body, or accessories that may go under the subtitle.
    @Test func aNarrowRowWhoseHeightDependsOnItsWidthDrawsAsViews() throws {
        func draws(_ rest: String, width: CGFloat = 400, depth: Int = 0) throws -> Bool {
            let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"a","subtitle":"b","badges":[{"text":"bug"}]\#(rest)}"#)
            return PanelDrawn.draws(stacked: row, depth: depth, in: PanelRowRoom(width: width, geometry: .mac), geometry: .mac)
        }
        let count = #","accessories":[{"kind":"count","value":3,"symbol":"bubble.left"},{"kind":"date","value":"2026-01-01T00:00:00Z"}]"#
        #expect(try draws(count))
        #expect(try draws("", width: 100))
        #expect(try !draws(#","body":"b""#))
        #expect(try !draws(count, width: 300), "no room for sure")
        #expect(try !draws(count, depth: 12))
        let counts = Array(repeating: #"{"kind":"count","value":3,"symbol":"bubble.left"}"#, count: 6).joined(separator: ",")
        #expect(try !draws(#","accessories":[\#(counts)]"#))
    }

    /// A drawing never shortens an accessory to the row, the views do.
    @Test func aNarrowRowsAccessoriesAloneDrawOnlyWithRoomForAll() throws {
        let row = try PanelPresentationTests.decode(PanelRow.self, #"""
        {"id":"r","title":"a","icon":{"symbol":"circle"},"accessories":[{"kind":"text","value":"\#(Self.long)"},{"kind":"count","value":12},{"kind":"count","value":345}]}
        """#)
        func draws(_ width: CGFloat) -> Bool { PanelDrawn.draws(stacked: row, depth: 0, in: PanelRowRoom(width: width, geometry: .mac), geometry: .mac) }
        #expect(!draws(220))
        #expect(draws(560))
    }

    @MainActor private final class Seen { var dates: [Date] = [] }
    private struct ClockReader: View {
        let seen: Seen
        @Environment(\.panelNow) private var now
        var body: some View { Color.clear.onChange(of: now, initial: true) { if let now { seen.dates.append(now) } } }
    }

    /// Each renewal must not start the schedule over: it would renew at every update from then on.
    @Test func theClockRenewsOncePerInterval() async {
        let seen = Seen()
        let window = TestWindow(width: 100, height: 100)
        window.contentView = NSHostingView(rootView: ClockReader(seen: seen).modifier(PanelClock(interval: 0.2)))
        window.show()
        while seen.dates.count < 4, !Task.isCancelled { await runMainLoop(for: 0.05) }
        window.close()
        for (date, next) in zip(seen.dates.dropFirst(), seen.dates.dropFirst(2)) { #expect(next.timeIntervalSince(date) > 0.15) }
    }
}
#endif
