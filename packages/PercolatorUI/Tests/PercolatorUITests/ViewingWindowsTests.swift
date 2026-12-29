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

    /// ADR 0056: two windows on one session, each on another agent's tab.
    @Test func windowsAnswerTheAgentsTheyShow() {
        let viewing = ViewingWindows()
        let host = Self.id.host
        let (one, two) = (AgentID(host: host, local: "a"), AgentID(host: host, local: "b"))
        #expect(viewing.viewed(on: .local) == ViewedAgents(sessions: [], agents: []))
        viewing.set(UUID(), HostSession(host: .local, session: Self.id), agents: [one])
        viewing.set(UUID(), HostSession(host: .local, session: Self.otherID), agents: [two])
        viewing.set(UUID(), HostSession(host: .remote("h-studio"), session: Self.id))
        #expect(viewing.viewed(on: .local) == ViewedAgents(sessions: [Self.id, Self.otherID], agents: [one, two]))
        #expect(viewing.viewed(on: .remote("h-studio")) == ViewedAgents(sessions: [Self.id]), "a window that names none shows them all")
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

    @Test func windowsAnswerThePanelTabsTheyShowPerHost() {
        let viewing = ViewingWindows()
        let studio = HostRef.remote("h-studio")
        let (one, two) = (PanelTabID(host: Self.id.host, local: "1"), PanelTabID(host: Self.id.host, local: "2"))
        let window = UUID()
        viewing.set(window, HostSession(host: .local, session: Self.id), panelTabs: [one])
        viewing.set(UUID(), HostSession(host: .local, session: Self.otherID), panelTabs: [two])
        #expect(viewing.panelTabs(on: .local) == [one, two])
        #expect(viewing.panelTabs(on: studio).isEmpty)
        viewing.set(window, nil)
        #expect(viewing.panelTabs(on: .local) == [two])
    }
}
