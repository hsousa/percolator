import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ConfigFileEditorTests {
    typealias Editor = ConfigFileEditor

    private static let tint = ["appearance", "tint"]
    private static let effort = ["agent", "effort"]

    /// Parses `text` as JSON5 the way the loader does; nil when it doesn't parse or isn't an object.
    private static func parsed(_ text: String) -> NSDictionary? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed) as? NSDictionary
    }

    private static func value(_ text: String, _ path: [String]) -> Any? {
        var current: Any? = parsed(text)
        for key in path { current = (current as? NSDictionary)?[key] }
        return current
    }

    /// Writers on many threads at once (`project.updateSetting`, `simulator.services`): every edit survives.
    @Test func concurrentWritersNeverLoseAnEdit() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.json")
        try "{}".write(to: file, atomically: true, encoding: .utf8)
        await withTaskGroup { group in
            for index in 0..<24 {
                group.addTask {
                    await BlockingIO.runToCompletion {
                        try? Editor.apply(file: file, keyPath: ["simulators", "services", "k\(index)"], value: .bool(true))
                    }
                }
            }
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        for index in 0..<24 { #expect(Self.value(text, ["simulators", "services", "k\(index)"]) as? Bool == true, "k\(index)") }
    }

    // MARK: set

    @Test func setReplacesOnlyTheValuePreservingCommentsAndOrder() throws {
        let text = """
        // leading comment
        {
          /* before */ "version": 1,
          "appearance": {
            "tint": "#000000", // inline
            "icon": {"symbol": "star"}
          },
          // trailing comment
          "agent": {"model": "opus"}
        }

        """
        let edited = try Editor.edit(text, keyPath: Self.tint, value: .string("#112233"))
        #expect(edited == text.replacingOccurrences(of: "\"#000000\"", with: "\"#112233\""))
    }

    @Test func setReplacesAnObjectValueWithACompactObject() throws {
        let text = "{\n  \"appearance\": {\n    \"icon\": {\n      \"image\": \"a.png\"\n    }\n  }\n}\n"
        let edited = try Editor.edit(text, keyPath: ["appearance", "icon"], value: .object([("symbol", .string("star"))]))
        #expect(edited == "{\n  \"appearance\": {\n    \"icon\": {\"symbol\": \"star\"}\n  }\n}\n")
    }

    @Test func setFindsUnquotedAndSingleQuotedKeys() throws {
        let text = "{\n  appearance: {\n    'tint': '#000000',\n  },\n}\n"
        let edited = try Editor.edit(text, keyPath: Self.tint, value: .string("#abcdef"))
        #expect(edited == "{\n  appearance: {\n    'tint': \"#abcdef\",\n  },\n}\n")
    }

    @Test func setMatchesKeysWrittenWithEscapes() throws {
        // `\` + line feed inside "n" is a JSON5 line continuation.
        let text = ##"{"appearance": {'t\x69nt': "#000000", "s": '🌟 \'q\'', "n": "a\\b\"\"## + "\n" + ##"c"}, "x": 1}"##
        let edited = try Editor.edit(text, keyPath: Self.tint, value: .string("#112233"))
        #expect(edited == text.replacingOccurrences(of: "\"#000000\"", with: "\"#112233\""))
        let inserted = try Editor.edit(text, keyPath: ["appearance", "s2"], value: .string("v"))
        #expect(Self.value(inserted, ["appearance", "s2"]) as? String == "v")
        #expect(Self.value(inserted, ["appearance", "s"]) as? String == "🌟 'q'")
    }

    @Test func crlfLineEndingsAreKept() throws {
        let text = "{\r\n  \"a\": 1,\r\n  \"b\": 2\r\n}\r\n"
        #expect(try Editor.edit(text, keyPath: ["b"], value: nil) == "{\r\n  \"a\": 1\r\n}\r\n")
        #expect(try Editor.edit(text, keyPath: ["a"], value: nil) == "{\r\n  \"b\": 2\r\n}\r\n")
        let inserted = try Editor.edit(text, keyPath: Self.effort, value: .string("x\ny"))
        #expect(inserted == "{\r\n  \"a\": 1,\r\n  \"b\": 2,\r\n  \"agent\": {\r\n    \"effort\": \"x\\ny\"\r\n  }\r\n}\r\n")
    }

    @Test func setToleratesJSON5Scalars() throws {
        let text = "{\n  a: 0x1F, b: .5, c: +Infinity, d: NaN, e: [1, {\"x\": [2]}, 'y'],\n  \"agent\": {\"effort\": \"low\"}\n}"
        let edited = try Editor.edit(text, keyPath: Self.effort, value: .string("high"))
        #expect(edited == text.replacingOccurrences(of: "\"low\"", with: "\"high\""))
    }

    @Test func setEscapesStrings() throws {
        let text = "{\n  \"agent\": {\n    \"model\": \"x\"\n  }\n}\n"
        let edited = try Editor.edit(text, keyPath: ["agent", "model"], value: .string("a\"b\\c\nd é 🌟"))
        #expect(edited.contains(#""model": "a\"b\\c\nd é 🌟""#))
        #expect(Self.value(edited, ["agent", "model"]) as? String == "a\"b\\c\nd é 🌟")
    }

    // MARK: insert

    @Test func insertIntoEmptyObject() throws {
        let edited = try Editor.edit("{}", keyPath: ["version"], value: .string("1"))
        #expect(edited == "{\n  \"version\": \"1\"\n}")
    }

    @Test func insertNestedWhenParentMissing() throws {
        let text = "{\n  \"version\": 1\n}\n"
        let edited = try Editor.edit(text, keyPath: Self.effort, value: .string("high"))
        #expect(edited == "{\n  \"version\": 1,\n  \"agent\": {\n    \"effort\": \"high\"\n  }\n}\n")
    }

    @Test func insertNestedWhenParentHasMembers() throws {
        let text = "{\n  \"agent\": {\n    \"model\": \"opus\" // pinned\n  }\n}\n"
        let edited = try Editor.edit(text, keyPath: Self.effort, value: .string("high"))
        #expect(edited == "{\n  \"agent\": {\n    \"model\": \"opus\", // pinned\n    \"effort\": \"high\"\n  }\n}\n")
    }

    @Test func insertAfterMemberWithTrailingCommaKeepsTheStyle() throws {
        let text = "{\n  \"version\": 1,\n}\n"
        let edited = try Editor.edit(text, keyPath: Self.tint, value: .string("#112233"))
        #expect(edited == "{\n  \"version\": 1,\n  \"appearance\": {\n    \"tint\": \"#112233\"\n  },\n}\n")
    }

    @Test func insertIntoSingleLineObject() throws {
        let edited = try Editor.edit(#"{"version": 1}"#, keyPath: ["agent", "effort"], value: .string("high"))
        #expect(Self.value(edited, Self.effort) as? String == "high")
        #expect(Self.value(edited, ["version"]) as? Int == 1)
    }

    @Test func insertObjectValue() throws {
        let edited = try Editor.edit("{\n  \"version\": 1\n}\n", keyPath: ["appearance", "icon"], value: .object([("symbol", .string("star"))]))
        #expect(edited == "{\n  \"version\": 1,\n  \"appearance\": {\n    \"icon\": {\"symbol\": \"star\"}\n  }\n}\n")
    }

    @Test func insertPreservesTabIndentation() throws {
        let text = "{\n\t\"version\": 1,\n\t\"agent\": {\n\t\t\"model\": \"opus\"\n\t}\n}\n"
        let nested = try Editor.edit(text, keyPath: Self.effort, value: .string("high"))
        #expect(nested == "{\n\t\"version\": 1,\n\t\"agent\": {\n\t\t\"model\": \"opus\",\n\t\t\"effort\": \"high\"\n\t}\n}\n")
        let created = try Editor.edit(text, keyPath: Self.tint, value: .string("#112233"))
        #expect(created == "{\n\t\"version\": 1,\n\t\"agent\": {\n\t\t\"model\": \"opus\"\n\t},\n\t\"appearance\": {\n\t\t\"tint\": \"#112233\"\n\t}\n}\n")
    }

    @Test func insertAfterMemberWithBlockCommentKeepsTheCommentWithIt() throws {
        let text = "{\n  \"a\": 1 /* c */\n}\n"
        let edited = try Editor.edit(text, keyPath: ["b"], value: .string("x"))
        #expect(edited == "{\n  \"a\": 1, /* c */\n  \"b\": \"x\"\n}\n")
    }

    @Test func intermediateNonObjectIsRefused() {
        #expect(throws: Editor.EditError.invalid(file: "", reason: "agent is not an object")) {
            try Editor.edit("{\"agent\": 3}", keyPath: Self.effort, value: .string("high"))
        }
    }

    // MARK: remove

    @Test func removeFirstMember() throws {
        let text = "{\n  // keep\n  \"a\": 1,\n  \"b\": 2,\n  \"c\": 3\n}\n"
        let edited = try Editor.edit(text, keyPath: ["a"], value: nil)
        #expect(edited == "{\n  // keep\n  \"b\": 2,\n  \"c\": 3\n}\n")
        #expect(Self.parsed(edited) != nil)
    }

    @Test func removeMiddleMember() throws {
        let text = "{\n  \"a\": 1,\n  \"b\": 2, // about b\n  // about c\n  \"c\": 3\n}\n"
        let edited = try Editor.edit(text, keyPath: ["b"], value: nil)
        #expect(edited == "{\n  \"a\": 1,\n  // about c\n  \"c\": 3\n}\n")
        #expect(Self.parsed(edited) != nil)
    }

    @Test func removeLastMember() throws {
        let text = "{\n  \"a\": 1,\n  \"b\": 2,\n  \"c\": 3\n}\n"
        let edited = try Editor.edit(text, keyPath: ["c"], value: nil)
        #expect(edited == "{\n  \"a\": 1,\n  \"b\": 2\n}\n")
        #expect(Self.parsed(edited) != nil)
    }

    @Test func removeLastMemberWithTrailingComma() throws {
        let text = "{\n  \"a\": 1,\n  \"b\": 2,\n}\n"
        let edited = try Editor.edit(text, keyPath: ["b"], value: nil)
        #expect(edited == "{\n  \"a\": 1,\n}\n")
    }

    @Test func removeInSingleLineObject() throws {
        #expect(try Editor.edit(#"{"a": 1, "b": 2, "c": 3}"#, keyPath: ["b"], value: nil) == #"{"a": 1, "c": 3}"#)
        #expect(try Editor.edit(#"{ "a": 1, "b": 2 }"#, keyPath: ["b"], value: nil) == #"{ "a": 1 }"#)
    }

    @Test func removeOnlyMemberKeepsAnEmptyObject() throws {
        let text = "{\n  \"version\": 1,\n  \"agent\": {\n    \"effort\": \"high\"\n  }\n}\n"
        let edited = try Editor.edit(text, keyPath: Self.effort, value: nil)
        #expect(edited == "{\n  \"version\": 1,\n  \"agent\": {}\n}\n")
        #expect(Self.parsed(edited) != nil)
    }

    @Test func removeLastMemberOnClosingBraceLineKeepsPreviousComment() throws {
        let text = "{\n  \"a\": 1, // about a\n  \"b\": 2 }"
        let edited = try Editor.edit(text, keyPath: ["b"], value: nil)
        #expect(edited.contains("// about a"))
        #expect(Self.value(edited, ["a"]) as? Int == 1)
        #expect(Self.value(edited, ["b"]) == nil)
    }

    @Test func removeSecondOfTwoMembersOnOneLineLeavesNoTrailingBlank() throws {
        let text = "{\n  \"a\": 1, \"b\": 2\n}\n"
        #expect(try Editor.edit(text, keyPath: ["b"], value: nil) == "{\n  \"a\": 1\n}\n")
        let trailing = "{\n  \"a\": 1, \"b\": 2,\n}\n"
        #expect(try Editor.edit(trailing, keyPath: ["b"], value: nil) == "{\n  \"a\": 1,\n}\n")
        let commented = "{\n  \"a\": 1, \"b\": 2 // c\n}\n"
        #expect(try Editor.edit(commented, keyPath: ["b"], value: nil) == "{\n  \"a\": 1 // c\n}\n")
    }

    @Test func removeMissingKeyIsANoOp() throws {
        let text = "{\n  \"version\": 1 // c\n}\n"
        #expect(try Editor.edit(text, keyPath: Self.effort, value: nil) == text)
        #expect(try Editor.edit(text, keyPath: ["nope"], value: nil) == text)
    }

    // MARK: refusal

    @Test func invalidTextIsRefused() {
        #expect(throws: Editor.EditError.self) { try Editor.edit(#"{ "a": "#, keyPath: ["a"], value: .string("x")) }
    }

    @Test func nonObjectTopLevelIsRefused() {
        #expect(throws: Editor.EditError.self) { try Editor.edit("[1, 2]", keyPath: ["a"], value: .string("x")) }
        #expect(throws: Editor.EditError.self) { try Editor.edit("3", keyPath: ["a"], value: .string("x")) }
    }

    // MARK: apply

    @Test func applyRefusesInvalidFileAndLeavesItUnchanged() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.json")
        let original = Data(#"{ "a": "#.utf8)
        try original.write(to: file)
        #expect(throws: Editor.EditError.invalid(file: ".percolator.json", reason: "not valid JSON5")) {
            try Editor.apply(file: file, keyPath: Self.tint, value: .string("#112233"))
        }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func applyCreatesMissingFileWithVersion() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.local.json")
        try Editor.apply(file: file, keyPath: Self.tint, value: .string("#112233"))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == "{\n  \"version\": 1,\n  \"appearance\": {\n    \"tint\": \"#112233\"\n  }\n}\n")
    }

    @Test func applyRemovalOnMissingFileCreatesNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.local.json")
        try Editor.apply(file: file, keyPath: Self.tint, value: nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func applyWritesAtomicallyAndPreservesPermissions() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.local.json")
        try "{\n  // mine\n  \"version\": 1\n}\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try Editor.apply(file: file, keyPath: Self.effort, value: .string("high"))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == "{\n  // mine\n  \"version\": 1,\n  \"agent\": {\n    \"effort\": \"high\"\n  }\n}\n")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path) == [".percolator.local.json"])
    }

    @Test func applyRefusesASymlinkAndWritesNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let real = temp.url.appending(path: "real.json")
        let original = "{\n  \"version\": 1\n}\n"
        try original.write(to: real, atomically: true, encoding: .utf8)
        let link = temp.url.appending(path: ".percolator.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let refusal = Editor.EditError.notRegularFile(file: ".percolator.json", reason: "is a symbolic link; Percolator won't write through it")
        #expect(throws: refusal) { try Editor.apply(file: link, keyPath: Self.effort, value: .string("high")) }
        #expect(throws: refusal) { try Editor.apply(file: link, keyPath: Self.effort, value: nil) }
        #expect(try String(contentsOf: real, encoding: .utf8) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path).sorted() == [".percolator.json", "real.json"])

        // Dangling: the target is never created.
        let dangling = temp.url.appending(path: ".percolator.local.json")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: temp.url.appending(path: "gone.json"))
        #expect(throws: Editor.EditError.notRegularFile(file: ".percolator.local.json", reason: "is a symbolic link; Percolator won't write through it")) {
            try Editor.apply(file: dangling, keyPath: Self.effort, value: .string("high"))
        }
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: "gone.json").path))
    }

    @Test func applyRefusesADirectory() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let directory = temp.url.appending(path: ".percolator.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(throws: Editor.EditError.notRegularFile(file: ".percolator.json", reason: "isn't a regular file; Percolator won't write to it")) {
            try Editor.apply(file: directory, keyPath: Self.effort, value: .string("high"))
        }
    }

    @Test func applyRefusesNonUTF8AndLeavesItUnchanged() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.json")
        let original = Data([0x7B, 0xFF, 0xFE, 0x7D])
        try original.write(to: file)
        #expect(throws: Editor.EditError.invalid(file: ".percolator.json", reason: "not UTF-8")) {
            try Editor.apply(file: file, keyPath: Self.tint, value: .string("#112233"))
        }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func applyWithEqualValueDoesNotWrite() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.json")
        try "{\n  \"agent\": {\"effort\": \"high\"}\n}\n".write(to: file, atomically: true, encoding: .utf8)
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        try Editor.apply(file: file, keyPath: Self.effort, value: .string("high"))
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(after[.systemFileNumber] as? UInt64 == before[.systemFileNumber] as? UInt64)
        #expect(after[.modificationDate] as? Date == past)
    }

    @Test func applyRefusesNonObjectTopLevelAndLeavesItUnchanged() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: ".percolator.json")
        let original = Data("[1]".utf8)
        try original.write(to: file)
        #expect(throws: Editor.EditError.invalid(file: ".percolator.json", reason: "top level is not an object")) {
            try Editor.apply(file: file, keyPath: Self.tint, value: .string("#112233"))
        }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func applyFailedWriteLeavesOriginalAndNoStrayFiles() throws {
        let temp = try TempDir()
        let manager = FileManager.default
        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temp.url.path)
            temp.remove()
        }
        let file = temp.url.appending(path: ".percolator.json")
        let original = Data("{\n  \"version\": 1\n}\n".utf8)
        try original.write(to: file)
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: temp.url.path)
        do {
            try Editor.apply(file: file, keyPath: Self.effort, value: .string("high"))
            Issue.record("expected .io")
        } catch {
            if case .io = error {} else { Issue.record("expected .io, got \(error)") }
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temp.url.path)
        #expect(try Data(contentsOf: file) == original)
        #expect(try manager.contentsOfDirectory(atPath: temp.url.path) == [".percolator.json"])
    }

    // MARK: numbers, batches

    @Test func setAndInsertIntegers() throws {
        let text = "{\n  \"remote\": {\"port\": 1}\n}\n"
        #expect(try Editor.edit(text, keyPath: ["remote", "port"], value: .int(8123)) == "{\n  \"remote\": {\"port\": 8123}\n}\n")
        let inserted = try Editor.edit("{}", keyPath: ["n"], value: .array([.int(-2), .int(0)]))
        #expect(Self.value(inserted, ["n"]) as? [Int] == [-2, 0])
        #expect(Editor.JSONValue.int(1) != .bool(true))
        #expect(Editor.JSONValue.int(1) == .int(1))
    }

    @Test func applyBatchWritesEveryEditOnce() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        let text = "{\n  // keep\n  \"agent\": {\"effort\": \"low\", \"gone\": \"x\"}\n}\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        try Editor.apply(file: file, edits: [
            (keyPath: Self.effort, value: .string("high")),
            (keyPath: Self.tint, value: .string("#112233")),
            (keyPath: ["agent", "gone"], value: nil)
        ])
        let edited = try String(contentsOf: file, encoding: .utf8)
        #expect(edited.hasPrefix("{\n  // keep\n  \"agent\": {\"effort\": \"high\""))
        #expect(Self.value(edited, Self.effort) as? String == "high")
        #expect(Self.value(edited, ["agent", "gone"]) == nil)
        #expect(Self.value(edited, Self.tint) as? String == "#112233")
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path) == ["config.json"])
    }

    @Test func applyBatchIsAllOrNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        let original = Data("{\n  \"agent\": \"flat\",\n  \"x\": 1\n}\n".utf8)
        try original.write(to: file)
        #expect(throws: Editor.EditError.invalid(file: "config.json", reason: "agent is not an object")) {
            try Editor.apply(file: file, edits: [
                (keyPath: ["x"], value: .int(2)),
                (keyPath: Self.effort, value: .string("high"))
            ])
        }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func applyBatchOfRemovalsOnMissingFileCreatesNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        try Editor.apply(file: file, edits: [(keyPath: Self.tint, value: nil), (keyPath: Self.effort, value: nil)])
        try Editor.apply(file: file, edits: [])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
