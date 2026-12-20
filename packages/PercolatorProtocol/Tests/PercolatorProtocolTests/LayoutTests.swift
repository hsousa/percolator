import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct LayoutTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let terminalA = TerminalID(host: host, local: "t1")
    static let terminalB = TerminalID(host: host, local: "t2")

    static func info(_ id: TerminalID) -> TerminalInfo {
        TerminalInfo(id: id, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
    }

    static func session(terminals: [TerminalID] = [], agents: [AgentID] = [agent], layout: SessionLayout? = nil) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
            status: .idle, agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            terminals: terminals.map(info), createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: layout
        )
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func knownSurfacesRoundTrip() throws {
        for surface in [Surface.agent(Self.agent), .diff, .terminal(Self.terminalA)] {
            #expect(try roundTrip(surface) == surface)
        }
    }

    @Test func unknownSurfaceKindsSurviveARoundTrip() throws {
        let json = Data(#"{"id":"x","kind":"simulator"}"#.utf8)
        let surface = try PercolatorJSON.decoder().decode(Surface.self, from: json)
        #expect(surface == .unknown(kind: "simulator", id: "x"))
        let encoded = try #require(String(data: PercolatorJSON.encoder().encode(surface), encoding: .utf8))
        #expect(encoded == #"{"id":"x","kind":"simulator"}"#)
    }

    @Test func aKnownKindWithoutAUsableIDDecodesAsUnknownInsteadOfFailingTheLayout() throws {
        let surface = try PercolatorJSON.decoder().decode(Surface.self, from: Data(#"{"kind":"agent"}"#.utf8))
        #expect(surface == .unknown(kind: "agent", id: nil))
    }

    @Test func anUnknownSurfaceKeepsItsOtherFieldsThroughARoundTrip() throws {
        let json = #"{"device":"iPhone","id":"x","kind":"simulator","scale":{"x":2,"y":[1,null]}}"#
        let surface = try PercolatorJSON.decoder().decode(Surface.self, from: Data(json.utf8))
        guard case let .unknown(kind, id, extra) = surface else { Issue.record("expected unknown"); return }
        #expect(kind == "simulator")
        #expect(id == "x")
        #expect(extra["device"] == .string("iPhone"))
        #expect(Set(extra.keys) == ["device", "scale"])
        let encoded = try #require(String(data: PercolatorJSON.encoder().encode(surface), encoding: .utf8))
        #expect(encoded == json)
    }

    @Test func aKnownKindWithoutAUsableIDKeepsItsOtherFields() throws {
        let surface = try PercolatorJSON.decoder().decode(Surface.self, from: Data(#"{"kind":"agent","note":1}"#.utf8))
        #expect(surface == .unknown(kind: "agent", id: nil, extra: ["note": .number(1)]))
    }

    @Test func aSurfaceWithoutAKindDecodesAsUnknownAndEncodesWithoutOne() throws {
        let surface = try PercolatorJSON.decoder().decode(Surface.self, from: Data(#"{"id":"x"}"#.utf8))
        #expect(surface == .unknown(kind: "", id: "x"))
        let encoded = try #require(String(data: PercolatorJSON.encoder().encode(surface), encoding: .utf8))
        #expect(encoded == #"{"id":"x"}"#)
        #expect(try PercolatorJSON.decoder().decode(Surface.self, from: Data("{}".utf8)) == .unknown(kind: "", id: nil))
    }

    @Test func aLayoutKeepsAMalformedNeighbourFromErasingKnownTabsAndStaysDecodable() throws {
        let json = #"{"main":[{"kind":"diff"},{"kind":"simulator","id":"s","extra":true},{}]}"#
        let layout = try PercolatorJSON.decoder().decode(SessionLayout.self, from: Data(json.utf8))
        try #require(layout.main.count == 3)
        #expect(layout.main[0] == .diff)
    }

    @Test func fractionsAreClampedOnDecode() throws {
        let layout = try PercolatorJSON.decoder().decode(SessionLayout.self, from: Data(#"{"bottomFraction":5,"sideFraction":-1}"#.utf8))
        #expect(layout.bottomFraction == SessionLayout.fractionRange.upperBound)
        #expect(layout.sideFraction == SessionLayout.fractionRange.lowerBound)
        let inRange = try PercolatorJSON.decoder().decode(SessionLayout.self, from: Data(#"{"bottomFraction":0.45}"#.utf8))
        #expect(inRange.bottomFraction == 0.45)
        #expect(inRange.sideFraction == SessionLayout.defaultSideFraction)
    }

    @Test func aNonFiniteFractionFallsBackToTheDefault() throws {
        let decoder = PercolatorJSON.decoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        let layout = try decoder.decode(SessionLayout.self, from: Data(#"{"bottomFraction":"nan","sideFraction":"inf"}"#.utf8))
        #expect(layout.bottomFraction == SessionLayout.defaultBottomFraction)
        #expect(layout.sideFraction == SessionLayout.defaultSideFraction)
    }

    @Test func surfaceIDsAreStableAndDistinct() {
        let ids = [Surface.agent(Self.agent), .diff, .terminal(Self.terminalA), .terminal(Self.terminalB), .unknown(kind: "simulator", id: "x")].map(\.id)
        #expect(Set(ids).count == 5)
        #expect(Surface.diff.id == "diff")
        #expect(Surface.agent(Self.agent).id == "agent:h:a")
        #expect(Surface.terminal(Self.terminalA).id == "terminal:h:t1")
    }

    @Test func aLayoutMissingEveryFieldDecodesAsDefaults() throws {
        let layout = try PercolatorJSON.decoder().decode(SessionLayout.self, from: Data("{}".utf8))
        #expect(layout == SessionLayout())
        #expect(layout.bottomFraction == 0.3)
        #expect(layout.sideFraction == 0.5)
        #expect(layout.sideCollapsed)
        #expect(!layout.bottomCollapsed)
    }

    /// #820: a new session's side region takes half the window; a stored width (dragged or an older default) is kept.
    @Test func aNewLayoutsSideRegionTakesHalfAndAStoredWidthIsKept() throws {
        #expect(SessionLayout.default(for: Self.session()).sideFraction == 0.5)
        #expect(SessionLayout().sideFraction == 0.5)
        let stored = try PercolatorJSON.decoder().decode(SessionLayout.self, from: Data(#"{"sideFraction":0.3}"#.utf8))
        #expect(stored.sideFraction == 0.3)
    }

    @Test func aRegionFromANewerPeerDecodesAsMain() throws {
        let region = try PercolatorJSON.decoder().decode(LayoutRegion.self, from: Data(#""floating""#.utf8))
        #expect(region == .main)
    }

    @Test func theDefaultLayoutPutsAgentsInMainAndTerminalsInBottom() {
        let layout = SessionLayout.default(for: Self.session(terminals: [Self.terminalA]))
        #expect(layout.main == [.agent(Self.agent)])
        #expect(layout.bottom == [.terminal(Self.terminalA)])
        #expect(layout.side.isEmpty)
        #expect(!layout.bottomCollapsed)
        #expect(SessionLayout.default(for: Self.session()).bottomCollapsed)
    }

    /// #893: `droppingRetiredHome` removes only `home` tabs, from every region, keeping the rest of the layout.
    @Test func droppingRetiredHomeKeepsEverythingElse() {
        let home = Surface.unknown(kind: "home", id: nil)
        let other = Surface.unknown(kind: "hologram", id: "x")
        let layout = SessionLayout(
            main: [home, .agent(Self.agent)], bottom: [.terminal(Self.terminalA), home], side: [other, home],
            bottomFraction: 0.4, sideFraction: 0.3, bottomCollapsed: true, sideCollapsed: true
        )
        let dropped = layout.droppingRetiredHome()
        #expect(dropped.main == [.agent(Self.agent)])
        #expect(dropped.bottom == [.terminal(Self.terminalA)])
        #expect(dropped.side == [other])
        #expect(dropped.bottomFraction == 0.4 && dropped.sideFraction == 0.3)
        #expect(dropped.bottomCollapsed && dropped.sideCollapsed)
        #expect(SessionLayout(main: [.agent(Self.agent)]).droppingRetiredHome() == SessionLayout(main: [.agent(Self.agent)]))
    }

    @Test func reconcilingDropsGoneSurfacesAndAppendsNewOnesToTheirDefaultRegion() {
        let old = Self.session(terminals: [Self.terminalA])
        let new = Self.session(terminals: [Self.terminalB])
        let layout = SessionLayout(main: [.agent(Self.agent), .diff], bottom: [.terminal(Self.terminalA)], side: [.unknown(kind: "simulator", id: nil)])
        let result = layout.reconciled(from: old, to: new)
        #expect(result.main == [.agent(Self.agent), .diff])
        #expect(result.bottom == [.terminal(Self.terminalB)])
        #expect(result.side == [.unknown(kind: "simulator", id: nil)])
    }

    @Test func reconciledDropsSimulatorSurfacesWhoseTabIsGone() {
        let first = SimulatorTabID(host: Self.host, local: "t1")
        let second = SimulatorTabID(host: Self.host, local: "t2")
        let layout = SessionLayout(main: [.agent(Self.agent), .simulator(first)], side: [.simulator(second)])
        var old = Self.session(layout: layout)
        old.simulatorTabs = [SimulatorTab(id: first), SimulatorTab(id: second, udid: "U")]
        var new = old
        new.simulatorTabs = [SimulatorTab(id: first)]
        let result = layout.reconciled(from: old, to: new)
        #expect(result.main == [.agent(Self.agent), .simulator(first)])
        #expect(result.side.isEmpty)
        new.simulatorTabs = nil
        let none = layout.reconciled(from: old, to: new)
        #expect(none.main == [.agent(Self.agent)])
        #expect(none.side.isEmpty)
    }

    @Test func reconcilingDoesNotMoveATerminalTheUserAlreadyPlaced() {
        let old = Self.session()
        let new = Self.session(terminals: [Self.terminalA])
        let layout = SessionLayout(main: [.terminal(Self.terminalA)])
        let result = layout.reconciled(from: old, to: new)
        #expect(result.main == [.terminal(Self.terminalA)])
        #expect(result.bottom.isEmpty)
    }

    @Test func regionLookupsAndAccessors() {
        var layout = SessionLayout(main: [.diff], bottom: [.terminal(Self.terminalA)])
        #expect(layout.region(of: .diff) == .main)
        #expect(layout.region(of: .terminal(Self.terminalA)) == .bottom)
        #expect(layout.region(of: .terminal(Self.terminalB)) == nil)
        layout.setSurfaces([.diff], in: .side)
        #expect(layout.surfaces(in: .side) == [.diff])
        #expect(layout.fraction(of: .main) == nil)
        #expect(layout.fraction(of: .bottom) == 0.3)
        #expect(!layout.isCollapsed(.main))
        #expect(layout.isCollapsed(.side))
    }

    @Test func layoutOpsRoundTrip() throws {
        let ops: [LayoutOp] = [
            .openTab(.diff, in: .main, at: nil), .openTab(.terminal(Self.terminalA), in: .bottom, at: 0), .closeTab(.diff),
            .moveTab(.diff, to: .side, at: 1), .setFraction(.bottom, 0.4), .setCollapsed(.side, false),
        ]
        for op in ops { #expect(try roundTrip(op) == op) }
    }

    @Test func layoutApplyIsAnOrdinaryRequestOnTheWire() throws {
        let params = LayoutApplyParams(sessionID: Self.session().id, op: .closeTab(.diff))
        let envelope = Envelope.request(id: 7, .layoutApply(params))
        #expect(try Envelope(frame: envelope.frame()) == envelope)
        #expect(Request.layoutApply(params).method == "layout.apply")
    }

    @Test func layoutApplyBatchEncodesAsOps() throws {
        let ops: [LayoutOp] = [.closeTab(.diff), .setCollapsed(.side, true)]
        let params = LayoutApplyParams(sessionID: Self.session().id, ops: ops)
        let object = try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(params)) as? [String: Any])
        #expect((object["ops"] as? [Any])?.count == 2)
        #expect(object["op"] == nil)
        #expect(try PercolatorJSON.decoder().decode(LayoutApplyParams.self, from: JSONSerialization.data(withJSONObject: object)) == params)
        #expect(LayoutApplyParams(sessionID: params.sessionID, op: .closeTab(.diff)).ops == [.closeTab(.diff)])
    }

    @Test func aSessionWithoutALayoutDecodesAndGetsTheDefault() throws {
        let session = Self.session(terminals: [Self.terminalA])
        let object = try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(session)) as? [String: Any])
        #expect(object["layout"] == nil)
        let decoded = try PercolatorJSON.decoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.layout == nil)
        #expect(decoded.effectiveLayout == SessionLayout.default(for: decoded))
    }

    @Test func aStoredLayoutWinsOverTheDefault() throws {
        let stored = SessionLayout(main: [.diff])
        let session = Self.session(layout: stored)
        #expect(session.effectiveLayout == stored)
        #expect(try roundTrip(session) == session)
    }

    @Test func aTasksSurfaceRoundTripsWithItsKindAndID() throws {
        let data = try PercolatorJSON.encoder().encode(Surface.tasks(Self.agent))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["kind": "tasks", "id": "h:a"])
        #expect(try PercolatorJSON.decoder().decode(Surface.self, from: data) == .tasks(Self.agent))
        #expect(Surface.tasks(Self.agent).id == "tasks:h:a")
    }

    /// How a peer that doesn't know a surface kind reads it: kept, with its fields, so a round trip loses nothing. A
    /// `tasks` surface whose id is not an agent id takes the same path.
    @Test func aTasksSurfaceWithAMalformedIDIsKeptAsUnknown() throws {
        let json = Data(#"{"kind":"tasks","id":"nonsense"}"#.utf8)
        let surface = try PercolatorJSON.decoder().decode(Surface.self, from: json)
        #expect(surface == .unknown(kind: "tasks", id: "nonsense", extra: [:]))
        #expect(try PercolatorJSON.decoder().decode(Surface.self, from: PercolatorJSON.encoder().encode(surface)) == surface)
    }

    @Test func reconcilingDropsTheTasksTabOfARemovedAgent() {
        let keep = AgentID(host: Self.host, local: "keep"), gone = AgentID(host: Self.host, local: "gone")
        func session(_ agents: [AgentID]) -> Session {
            Session(
                id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "n", workspace: .root,
                status: .idle, agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
            )
        }
        let layout = SessionLayout(main: [.agent(keep), .tasks(keep), .agent(gone), .tasks(gone)])
        let reconciled = layout.reconciled(from: session([keep, gone]), to: session([keep]))
        #expect(reconciled.main == [.agent(keep), .tasks(keep)])
    }

    @Test func aFilesTabIsKeptWhenTheSessionChanges() {
        let session = Self.session()
        let layout = SessionLayout(main: [.files])
        #expect(layout.reconciled(from: session, to: session).main == [.files])
    }
}
