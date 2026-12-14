import Foundation
import Testing
@testable import PercolatorProtocol

/// `TerminalInfo.program` (#1392): the terminal's foreground program, most specific name first.
@Suite(.timeLimit(.minutes(1))) struct TerminalProgramWireTests {
    static let terminalID = TerminalID(host: HostID(rawValue: "h"), local: "t")

    static func info(program: [String]?) -> TerminalInfo {
        TerminalInfo(id: terminalID, name: "zsh", command: nil, cwd: "/w", createdAt: Date(timeIntervalSince1970: 0), program: program)
    }

    static func decode(_ json: String) throws -> TerminalInfo {
        try PercolatorJSON.decoder().decode(TerminalInfo.self, from: Data(json.utf8))
    }

    static let base = #""createdAt":"1970-01-01T00:00:00.000Z","cwd":"/w","id":"h:t","name":"zsh","state":"running""#

    @Test func encodesTheProgramGolden() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(Self.info(program: ["deploy.sh", "bash"])), as: UTF8.self)
        #expect(json == #"{"createdAt":"1970-01-01T00:00:00.000Z","cwd":"/w","id":"h:t","name":"zsh","program":["deploy.sh","bash"],"state":"running"}"#)
        #expect(try Self.decode(json) == Self.info(program: ["deploy.sh", "bash"]))
    }

    @Test func noProgramIsOmitted() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(Self.info(program: nil)), as: UTF8.self)
        #expect(!json.contains("program"))
    }

    @Test func anOlderPeerWithoutTheFieldDecodesNil() throws {
        #expect(try Self.decode("{\(Self.base)}").program == nil)
    }

    @Test func aMalformedFieldDecodesNilWithoutFailingTheInfo() throws {
        #expect(try Self.decode(#"{\#(Self.base),"program":"nvim"}"#).program == nil)
        #expect(try Self.decode(#"{\#(Self.base),"program":{"a":1}}"#).program == nil)
        #expect(try Self.decode(#"{\#(Self.base),"program":[]}"#).program == nil)
    }

    @Test func badEntriesAreDroppedAndTheRestBounded() throws {
        let long = String(repeating: "x", count: 500)
        let decoded = try Self.decode(#"{\#(Self.base),"program":[1,"nvim",null,"  ","‮git\u0007",{"x":1},"\#(long)","a","b","c"]}"#)
        #expect(decoded.program == ["nvim", "git", String(repeating: "x", count: TerminalProgram.maxLength), "a"])
    }

    @Test func boundedCleansCutsAndCaps() {
        #expect(TerminalProgram.bounded([]) == nil)
        #expect(TerminalProgram.bounded(["", " \n"]) == nil)
        #expect(TerminalProgram.bounded(["vi\u{200B}m", "zsh"]) == ["vim", "zsh"])
        #expect(TerminalProgram.bounded(["a", "b", "c", "d", "e"]) == ["a", "b", "c", "d"])
        #expect(TerminalProgram.bounded(["python", "python"]) == ["python"])
        #expect(TerminalProgram.bounded([String(repeating: "é", count: 200)])?.first?.count == TerminalProgram.maxLength)
    }
}
