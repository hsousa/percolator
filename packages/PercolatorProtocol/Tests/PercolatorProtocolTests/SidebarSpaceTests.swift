import Foundation
import Testing
@testable import PercolatorProtocol

/// #1579 (ADR 0060), protocol 231: a host's spaces in its sidebar layout.
@Suite(.timeLimit(.minutes(1))) struct SidebarSpaceTests {
    private static let host = HostID(rawValue: "h")

    private func pid(_ local: String) -> ProjectID { ProjectID(host: Self.host, local: local) }
    private func gid(_ local: String) -> GroupID { GroupID(host: Self.host, local: local) }
    private func spid(_ local: String) -> SpaceID { SpaceID(host: Self.host, local: local) }
    private func space(_ local: String, name: String? = nil) -> SidebarSpace { SidebarSpace(id: spid(local), name: name ?? local) }
    private func project(_ local: String, name: String? = nil, created: TimeInterval = 0) -> Project {
        Project(
            id: pid(local), name: name ?? local, path: "/p/\(local)", isGitRepository: false, createdAt: Date(timeIntervalSince1970: created))
    }
    private func decode(_ json: String) throws -> SidebarLayout {
        try PercolatorJSON.decoder().decode(SidebarLayout.self, from: Data(json.utf8))
    }
    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    /// `work`: a, group g with b; `home`: c.
    private var layout: SidebarLayout {
        SidebarLayout(
            entries: [.project(pid("a")), .project(pid("c")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")], space: spid("work")))],
            spaces: [space("work"), space("home")], projectSpaces: [pid("a"): spid("work"), pid("c"): spid("home")])
    }

    // MARK: Reading

    @Test func anEntryIsInTheSpaceItNames() {
        #expect(layout.entries.map { layout.space(of: $0) } == [spid("work"), spid("home"), spid("work")])
        #expect(layout.space(containing: pid("b")) == spid("work"))
        #expect(layout.space(containing: pid("c")) == spid("home"))
        #expect(layout.space(containing: pid("ghost")) == nil)
        #expect(layout.entries(in: spid("work")) == [layout.entries[0], layout.entries[2]])
        #expect(layout.entries(in: spid("ghost")).isEmpty)
    }

    @Test func aMissingOrUnknownSpaceReadsAsTheFirst() {
        var layout = layout
        layout.projectSpaces = [pid("c"): spid("gone")]
        #expect(layout.space(containing: pid("a")) == spid("work"))
        #expect(layout.space(containing: pid("c")) == spid("work"))
    }

    @Test func withoutSpacesNothingIsInOne() {
        let old = SidebarLayout(entries: [.project(pid("a"))])
        #expect(old.space(containing: pid("a")) == nil)
        #expect(old.entries(in: spid("work")) == old.entries)
    }

    // MARK: Effective

    @Test func effectiveNamesEveryEntrysSpace() {
        let stored = SidebarLayout(
            entries: [.project(pid("a")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")], space: spid("gone")))],
            spaces: [space("work"), space("home"), space("work", name: "Twice")],
            projectSpaces: [pid("a"): spid("home"), pid("b"): spid("home"), pid("ghost"): spid("home")])
        let result = stored.effective(projects: [project("a"), project("b"), project("new")], sessions: [])
        #expect(result.spaces.map(\.name) == ["work", "home"])
        // b is its group's; the group's space is gone; the new project goes to the first.
        #expect(result.projectSpaces == [pid("a"): spid("home"), pid("new"): spid("work")])
        #expect(result.entries.contains(.group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")], space: spid("work")))))
        #expect(result.effective(projects: [project("a"), project("b"), project("new")], sessions: []) == result)
    }

    @Test func effectiveWithoutSpacesNamesNone() {
        let stored = SidebarLayout(
            entries: [.group(SidebarGroup(id: gid("g"), name: "G", space: spid("gone")))], projectSpaces: [pid("a"): spid("gone")])
        let result = stored.effective(projects: [project("a")], sessions: [])
        #expect(result.projectSpaces.isEmpty)
        #expect(result.entries == [.group(SidebarGroup(id: gid("g"), name: "G")), .project(pid("a"))])
    }

    /// Alphabetical refills the slots of each space on its own: no project trades places with one of another space.
    @Test func alphabeticalSortsWithinEachSpace() {
        let stored = SidebarLayout(
            entries: [.project(pid("z")), .project(pid("y")), .project(pid("b")), .project(pid("a"))], projectSort: .alphabetical,
            spaces: [space("work"), space("home")],
            projectSpaces: [pid("z"): spid("work"), pid("y"): spid("home"), pid("b"): spid("work"), pid("a"): spid("home")])
        let result = stored.effective(projects: ["a", "b", "y", "z"].map { project($0) }, sessions: [])
        #expect(result.entries(in: spid("work")) == [.project(pid("b")), .project(pid("z"))])
        #expect(result.entries(in: spid("home")) == [.project(pid("a")), .project(pid("y"))])
    }

    // MARK: Wire

    @Test func theLayoutRoundTripsWithItsSpaces() throws {
        var layout = layout
        layout.spaces[0].icon = .symbol("briefcase")
        layout.spaces[0].color = .purple
        #expect(try roundTrip(layout) == layout)
    }

    @Test func theWireShapeIsPinned() throws {
        let layout = SidebarLayout(
            entries: [.project(pid("a"))], spaces: [SidebarSpace(id: spid("w"), name: "W", icon: .symbol("star"), color: .teal)],
            projectSpaces: [pid("a"): spid("w")])
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        let golden = #"{"entries":[{"id":"h:a","kind":"project","space":"h:w"}],"projectSort":"manual","sessionOrder":{},"sessionSort":"manual","# +
            #""spaces":[{"color":"teal","icon":{"symbol":"star"},"id":"h:w","name":"W"}]}"#
        #expect(String(decoding: try encoder.encode(layout), as: UTF8.self) == golden)
    }

    /// 247 (#1583)
    @Test func anEmojiAndAnyColourAreKept() throws {
        let custom = try #require(SpaceColor(hex: "#a1b2c3"))
        let space = SidebarSpace(id: spid("w"), name: "W", icon: .emoji("🏡"), color: custom)
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        #expect(String(decoding: try encoder.encode(space), as: UTF8.self) == ##"{"color":"#A1B2C3","icon":{"emoji":"🏡"},"id":"h:w","name":"W"}"##)
        #expect(try roundTrip(space) == space)
    }

    /// The six colours of 231 keep their names: layouts saved then load, and an older app shows them.
    @Test func theFirstSixColoursKeepTheirNames() throws {
        for (name, color) in zip(["blue", "teal", "green", "purple", "pink", "gray"], SpaceColor.named) {
            #expect(try PercolatorJSON.decoder().decode([SpaceColor].self, from: Data(#"["\#(name)"]"#.utf8)) == [color])
            #expect(String(decoding: try PercolatorJSON.encoder().encode([color]), as: UTF8.self) == #"["\#(name)"]"#)
            #expect(SpaceColor(hex: color.hex.lowercased()) == color)
        }
        #expect(try PercolatorJSON.decoder().decode([SpaceColor].self, from: Data(##"["plaid","#12","#GGGGGG",""]"##.utf8)) == [.gray, .gray, .gray, .gray])
        #expect(SpaceColor(hex: "blue") == nil)
    }

    /// What an app before 231 decodes: its entry reader takes the project and leaves `space`.
    @Test func anOlderAppStillReadsEveryEntry() throws {
        struct Old: Decodable { var entries: [SidebarEntry] }
        let old = try PercolatorJSON.decoder().decode(Old.self, from: PercolatorJSON.encoder().encode(layout))
        #expect(old.entries.count == 3)
        #expect(old.entries.first == .project(pid("a")))
    }

    @Test func malformedSpacesDropAlone() throws {
        let layout = try decode(#"""
        {"entries":[{"kind":"project","id":"h:a","space":7},{"kind":"project","id":"h:b","space":"h:w"},{"kind":"project","id":"h:b","space":"h:x"}],
        "spaces":[{"id":"h:w","name":"W","icon":{"photo":"x"},"color":"plaid"},{"id":"bad","name":"X"},{"id":"h:n"},"junk",
        {"id":"h:h","name":"H","icon":3,"color":4}]}
        """#)
        #expect(layout.projectSpaces == [pid("b"): spid("w")])
        #expect(layout.spaces == [SidebarSpace(id: spid("w"), name: "W", icon: .unknown), space("h", name: "H")])
        #expect(try decode(#"{"spaces":"none"}"#) == .empty)
    }

    @Test func opWireShapesArePinned() throws {
        let goldens: [(SidebarOp, String)] = [
            (.moveProject(pid("a"), group: nil, index: 0, space: spid("w")), #"{"moveProject":{"_0":"h:a","index":0,"space":"h:w"}}"#),
            (.moveGroup(gid("g"), index: 1, space: spid("w")), #"{"moveGroup":{"_0":"h:g","index":1,"space":"h:w"}}"#),
            (
                .createGroup(gid("g"), name: "G", index: 0, projectIDs: [], space: spid("w")),
                #"{"createGroup":{"_0":"h:g","index":0,"name":"G","projectIDs":[],"space":"h:w"}}"#
            ),
            (
                .createSpace(spid("w"), name: "W", icon: .symbol("star"), color: .blue, index: 1),
                #"{"createSpace":{"_0":"h:w","color":"blue","icon":{"symbol":"star"},"index":1,"name":"W"}}"#
            ),
            (.editSpace(spid("w"), icon: .letter), #"{"editSpace":{"_0":"h:w","icon":{"letter":true}}}"#),
            (.moveSpace(spid("w"), index: 2), #"{"moveSpace":{"_0":"h:w","index":2}}"#),
            (.deleteSpace(spid("w"), into: spid("h")), #"{"deleteSpace":{"_0":"h:w","into":"h:h"}}"#)
        ]
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        for (op, golden) in goldens {
            #expect(try PercolatorJSON.decoder().decode(SidebarOp.self, from: Data(golden.utf8)) == op)
            #expect(String(decoding: try encoder.encode(op), as: UTF8.self) == golden)
        }
    }

    @Test func addingAProjectNamesItsSpaceOnlyWhenSet() throws {
        #expect(try roundTrip(ProjectAddParams(path: "/x", space: spid("w"))).space == spid("w"))
        #expect(String(decoding: try PercolatorJSON.encoder().encode(ProjectAddParams(path: "x")), as: UTF8.self) == #"{"path":"x"}"#)
    }
}
