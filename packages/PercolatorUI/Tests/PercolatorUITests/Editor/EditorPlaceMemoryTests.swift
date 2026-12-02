import PercolatorClient
import Testing
@testable import PercolatorUI

/// Where each preview tab was (#1222): kept per window while the tab is off screen (another session shown).
@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorPlaceMemoryTests {
    private let place = EditorViewPlace(selection: EditorSelection(location: 12, length: 3), topLocation: 4)

    @Test func aStoredTabComesBack() {
        let memory = EditorPlaceMemory()
        #expect(memory.recall(tab: "h:t1", path: "a.md") == EditorTabPlace())
        memory.store(EditorTabPlace(place: place, showsSource: true), tab: "h:t1", path: "a.md")
        #expect(memory.recall(tab: "h:t1", path: "a.md") == EditorTabPlace(place: place, showsSource: true))
    }

    /// One tab per file: an entry for another path is not this file's.
    @Test func anotherPathIsNotRecalled() {
        let memory = EditorPlaceMemory()
        memory.store(EditorTabPlace(place: place, showsSource: true), tab: "h:t1", path: "a.md")
        #expect(memory.recall(tab: "h:t1", path: "b.md") == EditorTabPlace())
        #expect(memory.recall(tab: "h:t2", path: "a.md") == EditorTabPlace())
    }

    @Test func forgettingATabDropsIt() {
        let memory = EditorPlaceMemory()
        memory.store(EditorTabPlace(place: place, showsSource: true), tab: "h:t1", path: "a.md")
        memory.forget(tab: "h:t1")
        #expect(memory.recall(tab: "h:t1", path: "a.md") == EditorTabPlace())
    }

    /// Closed tabs never pile up: past the cap the least recently stored goes.
    @Test func theOldestGoesPastTheCap() {
        let memory = EditorPlaceMemory(capacity: 2)
        memory.store(EditorTabPlace(place: place), tab: "t1", path: "a")
        memory.store(EditorTabPlace(place: place), tab: "t2", path: "a")
        memory.store(EditorTabPlace(place: place), tab: "t1", path: "a")
        memory.store(EditorTabPlace(place: place), tab: "t3", path: "a")
        #expect(memory.recall(tab: "t1", path: "a").place == place, "stored again: newest")
        #expect(memory.recall(tab: "t2", path: "a") == EditorTabPlace())
        #expect(memory.recall(tab: "t3", path: "a").place == place)
    }
}
