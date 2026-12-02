import Foundation
import PercolatorClient

/// Where an editor view was (#1222): its selection and the first text location shown (UTF-16), restored when the tab
/// shows again.
public struct EditorViewPlace: Equatable, Sendable {
    public var selection: EditorSelection
    public var topLocation: Int

    public init(selection: EditorSelection, topLocation: Int) {
        self.selection = selection
        self.topLocation = topLocation
    }
}

/// A preview tab's place while it is off screen: the editor's place (nil: never shown) and Markdown's Source toggle.
public struct EditorTabPlace: Equatable, Sendable {
    public var place: EditorViewPlace?
    public var showsSource: Bool

    public init(place: EditorViewPlace? = nil, showsSource: Bool = false) {
        self.place = place
        self.showsSource = showsSource
    }
}

/// One window's tab places (#1222): stored as a preview tab leaves the screen (another session shown, the tab moved),
/// recalled when it shows again. Memory only; keyed by tab and path (one tab per file); the least recently stored go
/// past `capacity` so closed tabs never pile up.
@MainActor
public final class EditorPlaceMemory {
    private struct Entry {
        let path: String
        let place: EditorTabPlace
    }

    private let capacity: Int
    private var entries: [String: Entry] = [:]
    /// Tabs, least recently stored first.
    private var order: [String] = []

    public init(capacity: Int = 100) {
        self.capacity = max(1, capacity)
    }

    public func store(_ place: EditorTabPlace, tab: String, path: String) {
        order.removeAll { $0 == tab }
        order.append(tab)
        entries[tab] = Entry(path: path, place: place)
        while order.count > capacity { entries[order.removeFirst()] = nil }
    }

    /// The tab's place for `path`; an empty one when none is kept.
    public func recall(tab: String, path: String) -> EditorTabPlace {
        guard let entry = entries[tab], entry.path == path else { return EditorTabPlace() }
        return entry.place
    }

    public func forget(tab: String) {
        entries[tab] = nil
        order.removeAll { $0 == tab }
    }
}
