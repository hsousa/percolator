import Foundation
@testable import PercolatorCore
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing

/// What the store keeps (#1278): only short tool-input values are searchable; tool output is aged out after
/// `ConversationLog.toolOutputRetention`, keeping the call, the result row and whether it failed.
@Suite(.timeLimit(.minutes(1))) struct ToolOutputAgeOutTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func reply(_ input: [String: JSONValue]) -> ConversationItem {
        .assistant(AssistantMessage(
            id: "m", parentToolUseID: nil, blocks: [.text("hi"), .toolUse(ToolUse(id: "t", name: "Write", input: .object(input)))]
        ))
    }

    @Test func onlyShortToolInputValuesAreSearchable() {
        let limit = ConversationRows.maxIndexedInputLength
        let edge = String(repeating: "é", count: limit)
        let columns = ConversationRows.searchColumns(Self.reply([
            "content": .string(String(repeating: "x", count: limit + 1)), "file_path": .string("/src/A.swift"), "z": .string(edge),
        ]))
        #expect(columns.toolInputs == "/src/A.swift\n\(edge)")
        #expect(columns.toolNames == "Write")

        let onlyLong = ConversationRows.searchColumns(Self.reply(["content": .string(String(repeating: "x", count: limit + 1))]))
        #expect(onlyLong.toolInputs == nil && onlyLong.toolNames == "Write")
    }

    @Test func aResultRowCarriesItsWriteTime() throws {
        let result = ToolResult(toolUseID: "t1", content: "out", isError: false, truncated: false)
        #expect(try ConversationRows.row(result, at: Self.now).time == Self.now)
    }

    @Test func anAgedOutResultKeepsItsCallAndErrorButNotItsOutput() throws {
        let image = ToolResultImage(mimeType: "image/png", data: Data([1, 2, 3]), width: 2, height: 1)
        let answers = [QuestionAnswer(question: "Which?", answer: "This")]
        let result = ToolResult(
            toolUseID: "t1", content: "secret output", isError: true, truncated: true, images: [image], questionAnswers: answers,
            omittedBytes: 99
        )
        let row = try ConversationRows.row(result, at: Self.now)
        let aged = try #require(ConversationRows.agedOut(row.payload))
        let stored = StoredToolResult(toolUseID: "t1", isError: true, payload: aged)
        let rebuilt = ConversationRows.conversation(items: [], results: [stored]) { _ in nil }
        #expect(rebuilt.toolResults["t1"] == ToolResult(
            toolUseID: "t1", content: ConversationRows.agedOutText, isError: true, truncated: false, questionAnswers: answers
        ))
        #expect(ConversationRows.agedOut(Data("not json".utf8)) == nil)
    }

    /// The hourly maintenance pass ages out tool output older than the retention, then backs up when due.
    @Test func maintenanceAgesOutOldOutputAndBacksUp() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let database = try DaemonDatabase.open(at: paths.databaseFile)
        let store = ConversationStore(database)
        let owner = ConversationOwner(agentID: "h:a", sessionID: "h:s", projectID: "h:p", provider: "claude")
        _ = try store.openConversation(for: owner, newID: "c1", at: Self.now)
        let retention = ConversationLog.toolOutputRetention
        func result(_ id: String) -> ToolResult { ToolResult(toolUseID: id, content: "output \(id)", isError: false, truncated: false) }
        try store.write([
            .toolResult(try ConversationRows.row(result("old"), at: Self.now.addingTimeInterval(-retention - 1))),
            .toolResult(try ConversationRows.row(result("recent"), at: Self.now.addingTimeInterval(-retention + 60))),
        ], to: "c1")

        try ConversationLog.maintain(database, paths.databaseBackupsRoot, Self.now) { false }

        let rebuilt = ConversationRows.conversation(items: [], results: try store.toolResults(of: "c1")) { try? store.blob($0) }
        #expect(rebuilt.toolResults["old"]?.content == ConversationRows.agedOutText)
        #expect(rebuilt.toolResults["recent"]?.content == "output recent")
        #expect(BackupRotation.backups(in: paths.databaseBackupsRoot).count == 1)
        try database.close()
    }

    /// At shutdown the pass ages nothing more and takes no backup.
    @Test func aStoppingPassAgesNothingAndTakesNoBackup() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let database = try DaemonDatabase.open(at: paths.databaseFile)
        let store = ConversationStore(database)
        let owner = ConversationOwner(agentID: "h:a", sessionID: "h:s", projectID: "h:p", provider: "claude")
        _ = try store.openConversation(for: owner, newID: "c1", at: Self.now)
        let old = ToolResult(toolUseID: "old", content: "kept", isError: false, truncated: false)
        try store.write([.toolResult(try ConversationRows.row(old, at: .distantPast))], to: "c1")

        try ConversationLog.maintain(database, paths.databaseBackupsRoot, Self.now) { true }

        let rebuilt = ConversationRows.conversation(items: [], results: try store.toolResults(of: "c1")) { _ in nil }
        #expect(rebuilt.toolResults["old"]?.content == "kept")
        #expect(BackupRotation.backups(in: paths.databaseBackupsRoot).isEmpty)
        try database.close()
    }

    /// An age-out that fails never stops the day's backup.
    @Test func aFailingAgeOutStillBacksUp() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let database = try DaemonDatabase.open(at: paths.databaseFile)
        try database.execute(sql: "ALTER TABLE toolResult RENAME TO toolResultGone")
        try ConversationLog.maintain(database, paths.databaseBackupsRoot, Self.now) { false }
        #expect(BackupRotation.backups(in: paths.databaseBackupsRoot).count == 1)
        try database.close()
    }

    /// The log stamps each result row with its clock's time.
    @Test func theLogWritesResultsWithItsClock() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        let agent = AgentID(host: ConversationLogRig.host, local: "a1")
        rig.publish([
            .userMessage(UserMessage(id: "p", text: "go", parentToolUseID: nil, sentAt: Self.now)),
            .toolResult(ToolResult(toolUseID: "t1", content: "out", isError: false, truncated: false)),
        ], for: agent)
        await rig.log.sync()
        let store = try #require(await rig.log.store)
        let id = try #require(try store.openConversation(agentID: agent.description)?.id)
        #expect(try store.toolResults(of: id).map(\.time) == [Self.now])
    }
}
