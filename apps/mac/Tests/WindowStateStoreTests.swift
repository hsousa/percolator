import Foundation
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct WindowStateStoreTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "percolator-windows-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "windows.json")
    }

    private func store(
        _ file: URL, claimWindow: Duration = .seconds(600), now: @escaping @Sendable () -> Date = { Date() }
    ) -> WindowStateStore {
        WindowStateStore(file: file, claimWindow: claimWindow, now: now)
    }

    @Test func aSavedStateSurvivesAForceKillAndIsClaimedByTheFirstWindowWithoutAnId() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save("{\"a\":1}", for: id)

        let relaunched = store(file)
        let resolved = relaunched.resolve(storedID: "", storedState: "")
        #expect(resolved == WindowStateStore.Resolved(id: id, state: "{\"a\":1}"))
    }

    @Test func aWindowWithAStoredIdKeepsItsSceneStorageState() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save("copy", for: id)

        let resolved = store(file).resolve(storedID: id.uuidString, storedState: "scene")
        #expect(resolved == WindowStateStore.Resolved(id: id, state: "scene"))
    }

    @Test func aStoredIdWithNoSceneStateFallsBackToTheCopy() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save("copy", for: id)
        let resolved = store(file).resolve(storedID: id.uuidString, storedState: "")
        #expect(resolved.state == "copy")
    }

    @Test func eachEntryIsClaimedOnce() {
        let file = tempFile()
        let first = store(file)
        let a = first.resolve(storedID: "", storedState: "").id
        let b = first.resolve(storedID: "", storedState: "").id
        first.save("A", for: a)
        first.save("B", for: b)

        let relaunched = store(file)
        let one = relaunched.resolve(storedID: "", storedState: "")
        let two = relaunched.resolve(storedID: "", storedState: "")
        let three = relaunched.resolve(storedID: "", storedState: "")
        #expect(Set([one.id, two.id]) == Set([a, b]))
        #expect(Set([one.state, two.state]) == ["A", "B"])
        #expect(three.state.isEmpty && ![a, b].contains(three.id))
    }

    @Test func unclaimedEntriesAreDroppedWhenClaimingEnds() {
        let file = tempFile()
        let first = store(file)
        let kept = first.resolve(storedID: "", storedState: "").id
        let stale = first.resolve(storedID: "", storedState: "").id
        first.save("kept", for: kept)
        first.save("stale", for: stale)

        let relaunched = store(file)
        _ = relaunched.resolve(storedID: kept.uuidString, storedState: "")
        relaunched.endClaiming()
        #expect(relaunched.ids == [kept])
        #expect(store(file).ids == [kept], "the file lost it too")
    }

    @Test func afterClaimingEndsANewWindowDoesNotInheritAStaleState() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save("old", for: id)

        let relaunched = store(file)
        relaunched.endClaiming()
        let fresh = relaunched.resolve(storedID: "", storedState: "")
        #expect(fresh.state.isEmpty && fresh.id != id)
    }

    @Test func claimingEndsByItselfAfterTheClaimWindow() async throws {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save("old", for: id)

        let relaunched = store(file, claimWindow: .milliseconds(30))
        try await Task.sleep(for: .milliseconds(400))
        #expect(!relaunched.isClaiming)
        #expect(relaunched.ids.isEmpty)
    }

    @Test func aClosedWindowIsForgotten() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save("x", for: id)
        first.remove(id)
        #expect(store(file).ids.isEmpty)
    }

    @Test func oldEntriesAreIgnoredAndTheCountIsCapped() {
        let file = tempFile()
        let long = Date(timeIntervalSince1970: 1_000_000)
        let first = store(file, now: { long })
        first.save("old", for: UUID())

        let later = long.addingTimeInterval(WindowStateStore.maxAge + 10)
        let second = store(file, now: { later })
        #expect(second.ids.isEmpty)

        for index in 0..<(WindowStateStore.maxEntries + 5) {
            second.save("s\(index)", for: UUID())
        }
        #expect(store(file, now: { later }).ids.count == WindowStateStore.maxEntries)
    }

    @Test func aNewerOrUnreadableFileIsNeverOverwritten() throws {
        let file = tempFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let newer = Data(#"{"version":9,"windows":[]}"#.utf8)
        try newer.write(to: file)
        store(file).save("x", for: UUID())
        #expect(try Data(contentsOf: file) == newer)

        try Data("garbage".utf8).write(to: file)
        store(file).save("x", for: UUID())
        #expect(try Data(contentsOf: file) == Data("garbage".utf8))
    }

    @Test func aMissingFileIsAnEmptyStore() {
        #expect(store(tempFile()).ids.isEmpty)
    }

    @Test func theFileLivesNextToHostsJsonAndAUnitTestRunGetsItsOwn() {
        let home = URL(filePath: "/tmp/h")
        let normal = LaunchOptions(arguments: [], environment: [:])
        #expect(AppModel.windowsFile(options: normal, home: home).path == "/tmp/h/windows.json")
        var unit = normal
        unit.isUnitTesting = true
        #expect(!AppModel.windowsFile(options: unit, home: home).path.hasPrefix("/tmp/h"))
    }
}
