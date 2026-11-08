import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TaskOutputReaderTests {
    private func file(_ temp: TempDir, _ content: Data, _ taskID: String = "t1") throws -> String {
        let directory = temp.url.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(taskID).output")
        try content.write(to: url)
        return url.path
    }

    @Test func aSmallFileIsReadWholeWithItsSize() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = try file(temp, Data("hello\nworld\n".utf8))
        let answer = TaskOutputReader.read(path: path, taskID: "t1", offset: nil, running: true)
        #expect(answer == TaskOutput(text: "hello\nworld\n", nextOffset: 12, running: true, truncated: false))
    }

    @Test func aBigFileAnswersItsTailThenPagesFromAnOffset() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = try file(temp, Data(repeating: UInt8(ascii: "x"), count: 150_000))
        let tail = TaskOutputReader.read(path: path, taskID: "t1", offset: nil, running: false)
        #expect(tail.text.utf8.count == TaskOutputReader.maxBytes)
        #expect(tail.nextOffset == 150_000)
        #expect(tail.truncated)
        let first = TaskOutputReader.read(path: path, taskID: "t1", offset: 0, running: false)
        #expect(first.text.utf8.count == 65_536 && first.nextOffset == 65_536 && first.truncated)
        let second = TaskOutputReader.read(path: path, taskID: "t1", offset: first.nextOffset, running: false)
        #expect(second.nextOffset == 131_072 && second.truncated)
        let third = TaskOutputReader.read(path: path, taskID: "t1", offset: second.nextOffset, running: false)
        #expect(third.text.utf8.count == 18_928 && third.nextOffset == 150_000 && !third.truncated)
    }

    @Test func anOffsetAtTheEndAnswersNothingNewAndAnOffsetPastItOrNegativeAnswersTheTail() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = try file(temp, Data("abc".utf8))
        #expect(TaskOutputReader.read(path: path, taskID: "t1", offset: 3, running: true)
            == TaskOutput(text: "", nextOffset: 3, running: true, truncated: false))
        #expect(TaskOutputReader.read(path: path, taskID: "t1", offset: 99, running: true).text == "abc")
        #expect(TaskOutputReader.read(path: path, taskID: "t1", offset: -5, running: true).text == "abc")
    }

    @Test func aCutNeverSplitsACharacter() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // "a" then 40,000 two-byte characters: byte 65,535 is the lead byte of a pair cut by the 64 KiB limit.
        let path = try file(temp, Data("a".utf8) + Data(String(repeating: "é", count: 40_000).utf8))
        let first = TaskOutputReader.read(path: path, taskID: "t1", offset: 0, running: false)
        #expect(first.nextOffset == 65_535)
        #expect(!first.text.contains("\u{FFFD}"))
        let rest = TaskOutputReader.read(path: path, taskID: "t1", offset: first.nextOffset, running: false)
        #expect(!rest.text.contains("\u{FFFD}"))
        #expect(rest.nextOffset == 80_001)
    }

    @Test func aTailThatStartsInsideACharacterSkipsToTheNextOne() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // 90,000 bytes of three-byte characters: the tail starts at byte 24,464, the last byte of a character.
        let path = try file(temp, Data(String(repeating: "€", count: 30_000).utf8))
        let tail = TaskOutputReader.read(path: path, taskID: "t1", offset: nil, running: false)
        #expect(!tail.text.contains("\u{FFFD}"))
        #expect(tail.text.utf8.count == 65_535)
        #expect(tail.nextOffset == 90_000)
        #expect(tail.truncated)
    }

    @Test func aHalfWrittenCharacterAtTheEndWaitsWhileRunningAndShowsOnceFinished() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = try file(temp, Data("ab".utf8) + Data([0xC3]))
        let running = TaskOutputReader.read(path: path, taskID: "t1", offset: nil, running: true)
        #expect(running.text == "ab" && running.nextOffset == 2)
        let finished = TaskOutputReader.read(path: path, taskID: "t1", offset: nil, running: false)
        #expect(finished.text == "ab\u{FFFD}" && finished.nextOffset == 3)
    }

    @Test func binaryOutputDecodesWithReplacementCharacters() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = try file(temp, Data([0x00, 0xFF, 0xFE, 0x41]))
        let answer = TaskOutputReader.read(path: path, taskID: "t1", offset: nil, running: false)
        #expect(answer.text.hasSuffix("A"))
        #expect(answer.nextOffset == 4)
    }

    @Test func aMissingNilOrWrongShapedPathIsAnEmptyAnswer() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = try file(temp, Data("secret".utf8))
        let empty = TaskOutput(text: "", nextOffset: 0, running: false, truncated: false)
        #expect(TaskOutputReader.read(path: nil, taskID: "t1", offset: nil, running: false) == empty)
        #expect(TaskOutputReader.read(path: temp.url.appending(path: "tasks/gone.output").path, taskID: "gone", offset: nil, running: false) == empty)
        // Not the task's own file name, not under `tasks`, not absolute, with `..`, a wrong-shaped directory path.
        #expect(TaskOutputReader.read(path: path, taskID: "other", offset: nil, running: false) == empty)
        #expect(TaskOutputReader.read(path: "/etc/hosts", taskID: "hosts", offset: nil, running: false) == empty)
        #expect(TaskOutputReader.read(path: "tasks/t1.output", taskID: "t1", offset: nil, running: false) == empty)
        #expect(TaskOutputReader.read(path: temp.url.path + "/tasks/../tasks/t1.output", taskID: "t1", offset: nil, running: false) == empty)
        #expect(TaskOutputReader.read(path: temp.url.path + "/tasks", taskID: "tasks", offset: nil, running: false) == empty)
        #expect(!TaskOutputReader.isOutputPath(temp.url.path + "/notes/t1.output", taskID: "t1"))
        #expect(!TaskOutputReader.isOutputPath(path, taskID: "../t1"))
    }

    @Test func aSymlinkAsTheFileIsRefused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let target = temp.url.appending(path: "private.txt")
        try Data("private".utf8).write(to: target)
        let directory = temp.url.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appending(path: "t1.output")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(TaskOutputReader.read(path: link.path, taskID: "t1", offset: nil, running: false).text.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDirectoryAsTheFileIsAnEmptyAnswer() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let directory = temp.url.appending(path: "tasks/t1.output", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(TaskOutputReader.isOutputPath(directory.path, taskID: "t1"))
        #expect(TaskOutputReader.read(path: directory.path, taskID: "t1", offset: nil, running: false)
            == TaskOutput(text: "", nextOffset: 0, running: false, truncated: false))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFifoWithNoWriterIsAnEmptyAnswerAndNeverBlocks() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let directory = temp.url.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fifo = directory.appending(path: "t1.output")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        #expect(TaskOutputReader.read(path: fifo.path, taskID: "t1", offset: nil, running: true)
            == TaskOutput(text: "", nextOffset: 0, running: true, truncated: false))
    }
}
