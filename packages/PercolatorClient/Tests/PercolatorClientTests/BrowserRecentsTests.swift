import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserRecentsTests {
    static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
    static let other = ProjectID(host: HostID(rawValue: "h"), local: "q")

    /// A clock that moves one second per read.
    final class Ticker: Sendable {
        private let seconds = Mutex(0.0)
        func next() -> Date { seconds.withLock { $0 += 1; return Date(timeIntervalSince1970: $0) } }
    }

    private func makeRecents(file: URL? = nil) -> BrowserRecents {
        let ticker = Ticker()
        return BrowserRecents(file: file, now: { ticker.next() })
    }

    @Test func newestFirstDedupedKeepingAKnownTitle() {
        let recents = makeRecents()
        recents.record(url: "http://localhost:1/", title: "One", host: .local, project: Self.project)
        recents.record(url: "http://localhost:2/", title: nil, host: .local, project: Self.project)
        recents.record(url: "http://localhost:1/", title: nil, host: .local, project: Self.project)
        let entries = recents.entries(host: .local, project: Self.project)
        #expect(entries.map(\.url) == ["http://localhost:1/", "http://localhost:2/"])
        #expect(entries.first?.title == "One")
    }

    @Test func keepsTenPerHostAndProject() {
        let recents = makeRecents()
        for index in 0..<12 { recents.record(url: "http://localhost:\(index + 1)/", title: nil, host: .local, project: Self.project) }
        recents.record(url: "http://localhost:99/", title: nil, host: .remote("h-1"), project: Self.project)
        recents.record(url: "http://localhost:98/", title: nil, host: .local, project: Self.other)
        let entries = recents.entries(host: .local, project: Self.project)
        #expect(entries.count == BrowserRecents.perProject)
        #expect(entries.first?.url == "http://localhost:12/")
        #expect(recents.entries(host: .remote("h-1"), project: Self.project).map(\.url) == ["http://localhost:99/"])
        #expect(recents.entries(host: .local, project: Self.other).map(\.url) == ["http://localhost:98/"])
    }

    @Test func onlyWebPagesAreKept() {
        let recents = makeRecents()
        recents.record(url: "about:blank", title: "x", host: .local, project: Self.project)
        recents.record(url: "", title: nil, host: .local, project: Self.project)
        #expect(recents.entries(host: .local, project: Self.project).isEmpty)
    }

    @Test func theLeastRecentlyUsedProjectGoesPastTheLimit() {
        let recents = makeRecents()
        for index in 0...BrowserRecents.maxProjects {
            recents.record(url: "http://localhost:1/", title: nil, host: .local, project: ProjectID(host: HostID(rawValue: "h"), local: "p\(index)"))
        }
        #expect(recents.entries(host: .local, project: ProjectID(host: HostID(rawValue: "h"), local: "p0")).isEmpty)
        #expect(!recents.entries(host: .local, project: ProjectID(host: HostID(rawValue: "h"), local: "p\(BrowserRecents.maxProjects)")).isEmpty)
    }

    @Test func persistsToItsFile() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "recents-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "browser-recents.json")
        makeRecents(file: file).record(url: "https://example.com/", title: "Example", host: .local, project: Self.project)
        let reloaded = makeRecents(file: file).entries(host: .local, project: Self.project)
        #expect(reloaded.map(\.url) == ["https://example.com/"])
        #expect(reloaded.first?.title == "Example")
    }

    @Test func anUnreadableFileStartsEmpty() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "recents-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "browser-recents.json")
        try Data("not json".utf8).write(to: file)
        #expect(makeRecents(file: file).entries(host: .local, project: Self.project).isEmpty)
    }
}
