import Foundation
import PercolatorProtocol
import Testing

@Suite(.timeLimit(.minutes(1))) struct SlashCommandListTests {
    private static let projectID = ProjectID(host: HostID(rawValue: "h"), local: "p")

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func dropsALeadingSlashEmptiesAndDuplicates() {
        #expect(SlashCommandList.sanitized(["/compact", "", "/", "review", "compact", "ptr:issue"]) == ["compact", "review", "ptr:issue"])
    }

    @Test func dropsOverlongNamesAndControlCharacters() {
        let long = String(repeating: "a", count: SlashCommandList.maxNameBytes + 1)
        let edge = String(repeating: "b", count: SlashCommandList.maxNameBytes)
        #expect(SlashCommandList.sanitized([long, edge, "bad\nname", "tab\tname", "ok"]) == [edge, "ok"])
    }

    @Test func dropsNamesWithFormatCharacters() {
        #expect(SlashCommandList.sanitized(["evil\u{202E}name", "zero\u{200B}width", "bom\u{FEFF}", "fine"]) == ["fine"])
    }

    @Test func capsTheCount() {
        let names = (0..<(SlashCommandList.maxCount + 10)).map { "c\($0)" }
        #expect(SlashCommandList.sanitized(names).count == SlashCommandList.maxCount)
        #expect(SlashCommandList.sanitized(names).first == "c0")
    }

    @Test func projectWithoutSlashCommandsDecodesNil() throws {
        let json = #"{"id":"h:p","name":"n","path":"/","isGitRepository":false}"#
        let decoded = try PercolatorJSON.decoder().decode(Project.self, from: Data(json.utf8))
        #expect(decoded.slashCommands == nil)
    }

    @Test func projectSlashCommandsRoundTrip() throws {
        let project = Project(id: Self.projectID, name: "n", path: "/", isGitRepository: false, slashCommands: [.claude: ["compact"]])
        let decoded = try roundTrip(project)
        #expect(decoded == project)
        #expect(decoded.slashCommands == [.claude: ["compact"]])
    }

    @Test func snapshotWithoutSlashCommandsDecodesEmpty() throws {
        let snapshot = try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(#"{"projects":[],"sessions":[]}"#.utf8))
        #expect(snapshot.slashCommands.isEmpty)
    }

    @Test func snapshotSlashCommandsRoundTrip() throws {
        let snapshot = Snapshot(projects: [], sessions: [], slashCommands: [.claude: ["compact"]])
        let decoded = try roundTrip(snapshot)
        #expect(decoded == snapshot)
        #expect(decoded.slashCommands == [.claude: ["compact"]])
    }

    @Test func slashCommandsEventRoundTripsThroughItsEnvelope() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 1, event: .slashCommandsUpdated(provider: .claude, names: ["compact"])))
        #expect(try roundTrip(envelope) == envelope)
        #expect(Event.slashCommandsUpdated(provider: .claude, names: []).name == "slashCommands")
    }
}
