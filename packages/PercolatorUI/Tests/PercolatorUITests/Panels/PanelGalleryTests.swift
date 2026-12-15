import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PanelGalleryTests {
    @Test func thePagesCoverEveryComponentAndStateOfTheSpecExactlyOnce() throws {
        let covers = try PanelGallery.pages().flatMap(\.covers)
        #expect(Set(covers) == Set(PanelGallery.coverage))
        #expect(covers.count == Set(covers).count, "a state is covered by two pages")
        #expect(PanelGallery.coverage.count == Set(PanelGallery.coverage).count)
    }

    @Test func pagesHaveUniqueIdsAndATreeForTheFirstPanelAPI() throws {
        let pages = try PanelGallery.pages()
        #expect(!pages.isEmpty)
        #expect(Set(pages.map(\.id)).count == pages.count)
        for page in pages {
            let tree = try #require(try JSONSerialization.jsonObject(with: page.tree) as? [String: Any], "\(page.id)")
            #expect(tree["panelAPI"] as? Int == 1, "\(page.id)")
            #expect(tree["body"] is [String: Any], "\(page.id)")
        }
    }

    /// Structure backs the coverage list: every node, toolbar, field and accessory kind and every badge role appears.
    @Test func everyKindAndRoleAppearsInSomeTree() throws {
        var kinds = Set<String>(), roles = Set<String>(), styles = Set<String>()
        for page in try PanelGallery.pages() {
            Self.walk(try JSONSerialization.jsonObject(with: page.tree)) { object in
                if let kind = object["kind"] as? String { kinds.insert(kind) }
                if let role = object["role"] as? String { roles.insert(role) }
                if let style = object["style"] as? String { styles.insert(style) }
            }
        }
        let nodes: Set = ["list", "detail", "form", "grid", "board", "empty", "loading", "error"]
        let toolbar: Set = ["segmented", "picker", "search", "button", "toggle"]
        let fields: Set = ["text", "textarea", "picker", "segmented", "toggle"]
        let accessories: Set = ["text", "date", "count", "symbol", "progress"]
        #expect(nodes.union(toolbar).union(fields).union(accessories).isSubset(of: kinds))
        // `role` is only ever a colour role; buttons and actions take a `style`.
        #expect(Set(PanelTint.Role.allCases.map(\.rawValue)) == roles)
        #expect(styles == ["primary", "destructive"])
        #expect(kinds.contains("chart"), "the unknown-node page needs a kind no Percolator knows")
    }

    /// Tints are `#RRGGBB`, but one deliberately invalid one shows the neutral fallback.
    @Test func tintsAreValidButForTheOneShowingTheFallback() throws {
        var invalid: [String] = []
        for page in try PanelGallery.pages() {
            Self.walk(try JSONSerialization.jsonObject(with: page.tree)) { object in
                if let tint = object["tint"] as? String, TintHex.normalized(tint) == nil { invalid.append(tint) }
            }
        }
        #expect(invalid == ["nope"])
    }

    @Test func aMissingOrMalformedFixtureThrows() {
        #expect(throws: PanelGallery.LoadError.missingResource) { try PanelGallery.pages(in: nil) }
        #expect(throws: PanelGallery.LoadError.malformed) { try PanelGallery.pages(from: Data("{}".utf8)) }
        let noID = #"{"pages": [{"title": "T", "covers": [], "tree": {}}]}"#
        #expect(throws: PanelGallery.LoadError.malformed) { try PanelGallery.pages(from: Data(noID.utf8)) }
        // A tree that isn't an object throws rather than raising an Objective-C exception in JSONSerialization.
        for tree in [#""todo""#, "null", "3"] {
            let page = #"{"pages": [{"id": "p", "title": "T", "covers": [], "tree": \#(tree)}]}"#
            #expect(throws: PanelGallery.LoadError.malformed) { try PanelGallery.pages(from: Data(page.utf8)) }
        }
    }

    private static func walk(_ value: Any, _ visit: ([String: Any]) -> Void) {
        if let object = value as? [String: Any] {
            visit(object)
            for child in object.values { walk(child, visit) }
        } else if let array = value as? [Any] {
            for child in array { walk(child, visit) }
        }
    }
}
