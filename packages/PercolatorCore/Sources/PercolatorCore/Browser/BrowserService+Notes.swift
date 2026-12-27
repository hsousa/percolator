import Foundation
import PercolatorProtocol

extension BrowserPageElement {
    fileprivate func isPlaced(as other: BrowserPageElement) -> Bool {
        x == other.x && y == other.y && width == other.width && height == other.height && isShown == other.isShown
    }
}

/// What a new note holds of the page (#1644).
struct NotedElement: Sendable, Equatable {
    var view: PageView
    var element: PageElement
    /// The view as it was with the element there.
    var picture: BrowserPageCapture
}

extension BrowserElementLookup {
    /// The person's query as the host takes it; `invalidRequest` for one that names nothing.
    init(_ query: PageElementQuery, hover: Bool = false) throws {
        let point: Point?
        switch (query.x, query.y) {
        case (nil, nil): point = nil
        case let (x?, y?) where x.isFinite && y.isFinite: point = Point(x: x, y: y)
        default: throw ProtocolError(code: .invalidRequest, message: "A point needs x and y")
        }
        guard let selector = query.selector else {
            guard let point, query.move == nil else {
                throw ProtocolError(code: .invalidRequest, message: "Name an element by a point or a selector")
            }
            self = .point(x: point.x, y: point.y, hover: hover)
            return
        }
        guard (1...BrowserPageElement.maxHops).contains(selector.count),
              selector.allSatisfy({ !$0.isEmpty && $0.utf8.count <= BrowserPageElement.maxSelector }) else {
            throw ProtocolError(code: .invalidRequest, message: "That selector can't name an element")
        }
        self = switch query.move {
        case nil: .selector(selector)
        case .parent: .parent(of: selector)
        case .child: .child(of: selector, under: point)
        }
    }
}

/// The person's look at a page for notes (ADR 0069): host ops `element` and `capture`, never `cdp`, and never a takeover of
/// a tab an agent drives.
extension BrowserService {
    static let maxCaptureAttempts = 3

    func lookUpNoteElement(_ params: BrowserNoteLookupParams) async throws -> BrowserNoteFound {
        let lookup = try BrowserElementLookup(params.query, hover: params.hover == true)
        guard let page = try await lookUp(lookup, in: params.tabID) else { return BrowserNoteFound(view: nil, superseded: true) }
        return BrowserNoteFound(view: PageView(page), element: page.element.map(PageElement.init))
    }

    /// The element a new note is about and the view around it. The page may scroll or change while the picture is taken: the
    /// element is read again after it, and once more with a new picture when the view moved. Another page by then:
    /// `invalidRequest`, since the picture may show either.
    func noteElement(_ query: PageElementQuery, in tab: BrowserTabID) async throws -> NotedElement {
        guard var page = try await lookUp(try BrowserElementLookup(query), in: tab), var element = page.element else {
            throw ProtocolError(code: .notFound, message: "There is no element there")
        }
        var attempt = 1
        while true {
            let reply = try await perform(tab, origin: .person, takesOver: false, needsHostTab: true) { client, _ in
                try await client.send(.capture(tab: tab.local))
            }
            guard let picture = BrowserPageCapture(hostResult: reply?.result ?? [:]) else { throw Self.unreadablePage }
            // By selector: after a scroll, the point is over something else.
            let again: BrowserElementLookup = element.selector.isEmpty ? try BrowserElementLookup(query) : .selector(element.selector)
            guard let after = try await lookUp(again, in: tab) else { throw Self.unreadablePage }
            guard Self.isSameDocument(after.url, page.url) else {
                throw ProtocolError(code: .invalidRequest, message: "The page changed while the note was added. Try again.")
            }
            // The element too: a list scrolls, or late content moves it, without the page scrolling.
            let isStill = PageView(after) == PageView(page) && after.element.map { $0.isPlaced(as: element) } ?? false
            if isStill || attempt == Self.maxCaptureAttempts {
                return NotedElement(view: PageView(page), element: PageElement(element), picture: picture)
            }
            page = after
            if !element.selector.isEmpty, let moved = after.element { element = moved }
            attempt += 1
        }
    }

    /// A page may move its `#fragment` while it scrolls.
    private static func isSameDocument(_ one: String, _ other: String) -> Bool {
        one.prefix { $0 != "#" } == other.prefix { $0 != "#" }
    }

    private static let unreadablePage = ProtocolError(code: .browserUnavailable, message: "The browser couldn't read this page")

    /// nil: a newer hover lookup replaced it.
    private func lookUp(_ lookup: BrowserElementLookup, in tab: BrowserTabID) async throws -> BrowserPageLookup? {
        let reply = try await perform(tab, origin: .person, takesOver: false, needsHostTab: true) { client, _ in
            do {
                return try await client.send(.element(tab: tab.local, lookup))
            } catch BrowserHostError.host(let code, _) where code == BrowserHostOp.superseded {
                return nil
            }
        }
        guard let reply else { return nil }
        guard let page = BrowserPageLookup(hostResult: reply.result ?? [:]) else { throw Self.unreadablePage }
        return page
    }
}
