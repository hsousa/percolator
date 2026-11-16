import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct ViewingWindowsTests {
    static let id = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let otherID = SessionID(host: HostID(rawValue: "h"), local: "s2")

    @Test func windowsAnswerPerHost() {
        let viewing = ViewingWindows()
        let studio = HostRef.remote("h-studio")
        viewing.set(UUID(), HostSession(host: .local, session: Self.id))
        viewing.set(UUID(), HostSession(host: studio, session: Self.otherID))
        #expect(viewing.sessions(on: .local) == [Self.id])
        #expect(viewing.sessions(on: studio) == [Self.otherID])
    }

    @Test func viewingIsKeyedByHostPerWindow() {
        let viewing = ViewingWindows()
        let a = UUID(), b = UUID()
        let studio = HostRef.remote("h-studio")
        viewing.set(a, HostSession(host: .local, session: Self.id))
        viewing.set(b, HostSession(host: studio, session: Self.id))
        #expect(viewing.sessions(on: .local) == [Self.id])
        #expect(viewing.sessions(on: studio) == [Self.id])
        #expect(viewing.all.count == 2)
        viewing.set(a, nil)
        #expect(viewing.sessions(on: .local).isEmpty)
        #expect(viewing.sessions(on: studio) == [Self.id])
    }
}
