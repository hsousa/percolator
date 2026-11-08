import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SlashCommandDetailTests {
    private static func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    private static func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value), options: .fragmentsAllowed)
    }

    @Test func sanitizedDropsEmptyTextAndDuplicates() {
        let out = SlashCommandDetail.sanitized([
            .init(name: "/compact", description: "  ", argumentHint: ""),
            .init(name: "compact", description: "dup"),
            .init(name: "ptr:issue", description: "Work", argumentHint: "<n>"),
            .init(name: "bad\u{202E}name", description: "x"),
        ])
        #expect(out == [.init(name: "compact"), .init(name: "ptr:issue", description: "Work", argumentHint: "<n>")])
    }

    @Test func sanitizedCapsTextBytes() {
        let long = String(repeating: "é", count: 400)
        let out = SlashCommandDetail.sanitized([.init(name: "a", description: long, argumentHint: long)])
        #expect(out[0].description!.utf8.count <= SlashCommandDetail.maxDescriptionBytes)
        #expect(out[0].argumentHint!.utf8.count <= SlashCommandDetail.maxHintBytes)
    }

    @Test func sanitizedTurnsLineBreaksAndTabsIntoOneSpace() {
        let out = SlashCommandDetail.sanitized([
            .init(name: "a", description: "\n Line one\r\n\tline   two \u{2028}three\n", argumentHint: "<a>\t\t<b>"),
        ])
        #expect(out == [.init(name: "a", description: "Line one line two three", argumentHint: "<a> <b>")])
    }

    @Test func sanitizedStripsControlAndFormatCharacters() {
        let out = SlashCommandDetail.sanitized([
            // Bell, escape, a bidi override, zero-width space and joiner, BOM, a soft hyphen: all gone, nothing in their place.
            .init(name: "a", description: "Sa\u{0007}fe\u{001B}\u{202E}txt\u{200B}\u{200D}\u{FEFF}\u{00AD}!", argumentHint: "\u{2066}<n>\u{2069}"),
            // Whitespace around a stripped character still collapses to one space.
            .init(name: "b", description: "x \u{202E} y", argumentHint: "\u{0000}\u{200B}"),
            // Only control and format characters: nothing usable, so nil.
            .init(name: "c", description: "\u{202E}\u{200B}\n\t", argumentHint: "\u{0001}"),
        ])
        #expect(out == [
            .init(name: "a", description: "Safetxt!", argumentHint: "<n>"),
            .init(name: "b", description: "x y"),
            .init(name: "c"),
        ])
    }

    @Test func sanitizedKeepsOrdinaryUnicode() {
        let text = "Café — résumé 日本語 👍🏽"
        #expect(SlashCommandDetail.sanitized([.init(name: "a", description: text)]) == [.init(name: "a", description: text)])
    }

    @Test func truncationDropsTrailingWhitespace() {
        // The cap falls right after a space: the space would end the text, so it goes too.
        let description = String(repeating: "a", count: SlashCommandDetail.maxDescriptionBytes - 1) + " bb"
        let hint = String(repeating: "h", count: SlashCommandDetail.maxHintBytes - 1) + " <n>"
        let out = SlashCommandDetail.sanitized([.init(name: "a", description: description, argumentHint: hint)])
        #expect(out[0].description == String(repeating: "a", count: SlashCommandDetail.maxDescriptionBytes - 1))
        #expect(out[0].argumentHint == String(repeating: "h", count: SlashCommandDetail.maxHintBytes - 1))
    }

    @Test func truncationNeverSplitsAMultibyteCharacter() {
        // "é" is 2 bytes and starts one byte before the cap; "👍🏽" is one 8-byte character starting 3 bytes before it.
        let accent = String(repeating: "a", count: SlashCommandDetail.maxDescriptionBytes - 1) + "é"
        let emoji = String(repeating: "h", count: SlashCommandDetail.maxHintBytes - 3) + "👍🏽"
        let out = SlashCommandDetail.sanitized([.init(name: "a", description: accent, argumentHint: emoji)])
        #expect(out[0].description == String(repeating: "a", count: SlashCommandDetail.maxDescriptionBytes - 1))
        #expect(out[0].argumentHint == String(repeating: "h", count: SlashCommandDetail.maxHintBytes - 3))
        // Exactly at the cap: kept whole.
        let exact = String(repeating: "a", count: SlashCommandDetail.maxDescriptionBytes - 2) + "é"
        #expect(SlashCommandDetail.sanitized([.init(name: "a", description: exact)])[0].description == exact)
    }

    @Test func sanitizedCapsCount() {
        let many = (0..<(SlashCommandList.maxCount + 10)).map { SlashCommandDetail(name: "c\($0)") }
        #expect(SlashCommandDetail.sanitized(many).count == SlashCommandList.maxCount)
    }

    @Test func eventRoundTripsWithDetailsAndOmitsThemWhenEmpty() throws {
        let with = SequencedEvent(seq: 1, event: .slashCommandsUpdated(provider: .claude, names: ["a"], details: [.init(name: "a", description: "d")]))
        #expect(try Self.roundTrip(Envelope.event(with)) == .event(with))
        let bare = SequencedEvent(seq: 1, event: .slashCommandsUpdated(provider: .claude, names: ["a"]))
        let json = String(decoding: try PercolatorJSON.encoder().encode(Envelope.event(bare)), as: UTF8.self)
        #expect(!json.contains("details"))
    }

    @Test func oldEventPayloadDecodesWithoutDetails() throws {
        let payload = try Self.decode(ProviderSlashCommands.self, #"{"provider":"claude","names":["a"]}"#)
        #expect(payload.details == nil)
        #expect(payload.event == .slashCommandsUpdated(provider: .claude, names: ["a"], details: []))
    }

    @Test func snapshotDecodesWithoutField() throws {
        let snapshot = try Self.decode(Snapshot.self, #"{"projects":[],"sessions":[]}"#)
        #expect(snapshot.slashCommandDetails.isEmpty)
        let object = try #require(try Self.json(snapshot) as? [String: Any])
        #expect(object["slashCommandDetails"] == nil)
        let with = Snapshot(projects: [], sessions: [], slashCommandDetails: [.claude: [.init(name: "a", description: "d", argumentHint: "<x>")]])
        #expect(try Self.roundTrip(with) == with)
        let withObject = try #require(try Self.json(with) as? [String: Any])
        #expect((withObject["slashCommandDetails"] as? [String: Any])?.keys.sorted() == ["claude"])
    }

    @Test func hostileDetailsThrow() {
        for value in [#""x""#, #"[{"name":1}]"#, "5"] {
            #expect(throws: DecodingError.self) {
                try Self.decode(ProviderSlashCommands.self, #"{"provider":"claude","names":["a"],"details":\#(value)}"#)
            }
            #expect(throws: DecodingError.self) {
                try Self.decode(Snapshot.self, #"{"projects":[],"sessions":[],"slashCommandDetails":{"claude":\#(value)}}"#)
            }
        }
    }
}
