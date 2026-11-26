import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Synthetic Claude transcript lines (the shapes `ClaudeAdapter` reads in transcript mode; not recorded fixtures) and
/// installers for tests that need a transcript on disk (fork, attachment copy). History itself is served from the
/// conversation store, never rebuilt from these.
enum ConversationRebuildTests {
    static let conversationID = "00000000-0000-4000-8000-0000000000bb"
    static let t0 = ManagerFixture.now

    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func user(_ text: String, at date: Date?, uuid: String = UUID().uuidString) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        return #"{"type":"user","uuid":"\#(uuid)"\#(timestamp),"message":{"role":"user","content":"\#(text)"}}"#
    }

    static func assistant(_ text: String, id: String, at date: Date?) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        return #"{"type":"assistant"\#(timestamp),"message":{"id":"\#(id)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    static func command(_ name: String, at date: Date) -> String {
        #"{"type":"user","uuid":"\#(UUID().uuidString)","timestamp":"\#(stamp(date))","message":{"role":"user","content":"<command-name>/\#(name)</command-name>\n<command-message>\#(name)</command-message>\n<command-args></command-args>"}}"#
    }

    static func transcript(_ lines: [String]) -> Data {
        Data(lines.map { $0 + "\n" }.joined().utf8)
    }

    static func result(_ text: String, isError: Bool = false, durationMs: Int? = 1200, cost: Double? = 0.01) -> TurnResult {
        TurnResult(isError: isError, subtype: "success", text: text, durationMs: durationMs, costUSD: cost)
    }

    /// Points the session's agent at `transcript` as Claude session `id`.
    static func install(_ transcript: Data, as id: String = conversationID, for session: Session, in f: ManagerFixture) async throws {
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = id }
        let url = f.transcriptURL(for: id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try transcript.write(to: url)
    }

    /// A prompt line as Claude writes it: `permissionMode`, `cwd`, `sessionId` and `version` at the top level.
    static func prompt(_ text: String, mode: String?, at date: Date? = nil, sidechain: Bool = false) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        let permission = mode.map { #","permissionMode":"\#($0)""# } ?? ""
        return #"{"type":"user","isSidechain":\#(sidechain),"uuid":"\#(UUID().uuidString)"\#(timestamp)\#(permission),"cwd":"/work","sessionId":"sess-1","version":"2.1.296","message":{"role":"user","content":"\#(text)"}}"#
    }

    /// A reply line as Claude writes it: `message.model` and a top-level `effort`.
    static func reply(_ text: String, id: String, model: String, effort: String?, at date: Date? = nil, sidechain: Bool = false) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        let level = effort.map { #","effort":"\#($0)""# } ?? ""
        return #"{"type":"assistant","isSidechain":\#(sidechain)\#(timestamp)\#(level),"cwd":"/work","sessionId":"sess-1","version":"2.1.296","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
    }
}
