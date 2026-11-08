import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AttachmentResolutionTests {
    static let directory = URL(fileURLWithPath: "/home/projects/p/attachments/a")
    static let image = AttachmentInfo(id: AttachmentID(hashing: Data("i".utf8)), name: "shot.png", kind: .image, mimeType: "image/png", size: 9)
    static let file = AttachmentInfo(id: AttachmentID(hashing: Data("f".utf8)), name: "log.txt", kind: .file, mimeType: "text/plain", size: 3)
    static let image2 = AttachmentInfo(id: AttachmentID(hashing: Data("i2".utf8)), name: "two.png", kind: .image, mimeType: "image/png", size: 9)
    static let index = [image.id: image, file.id: file, image2.id: image2]

    static func message(_ text: String, _ attachments: [PromptAttachment]? = nil) -> AgentEvent {
        .userMessage(UserMessage(id: "u", text: text, parentToolUseID: nil, attachments: attachments))
    }

    static func entry(_ number: Int, _ info: AttachmentInfo) -> PromptAttachment { PromptAttachment(number: number, id: info.id, info: info) }

    @Test func trailingTokenNumbers() {
        #expect(AttachmentResolution.trailingTokenNumber("look [Image #3]") == 3)
        #expect(AttachmentResolution.trailingTokenNumber("[File #12]") == 12)
        #expect(AttachmentResolution.trailingTokenNumber("[Image #3] then") == nil)
        #expect(AttachmentResolution.trailingTokenNumber("") == nil)
    }

    @Test func placeholdersBecomeIndexEntriesWithTheirTokenNumbersAndUnknownOnesGo() {
        let unknown = AttachmentResolution.placeholder(AttachmentID(hashing: Data("u".utf8)), number: 4)
        let resolved = AttachmentResolution.resolve(
            Self.message("[Image #1][Image #4]", [AttachmentResolution.placeholder(Self.image.id, number: 1), unknown]), index: Self.index, directory: Self.directory
        )
        #expect(resolved == Self.message("[Image #1][Image #4]", [Self.entry(1, Self.image)]))
        let none = AttachmentResolution.resolve(Self.message("t", [unknown]), index: Self.index, directory: Self.directory)
        #expect(none == Self.message("t", nil))
    }

    @Test func aGapKeepsTheTokenNumbers() {
        // #1 was removed from the draft before sending: #2 and #3 stay #2 and #3.
        let sha = Self.file.id.rawValue
        let text = "a [Image #2] b [File #3: /home/projects/p/attachments/a/\(sha)/log.txt]"
        let resolved = AttachmentResolution.resolve(Self.message(text, [AttachmentResolution.placeholder(Self.image.id, number: 2)]), index: Self.index, directory: Self.directory)
        #expect(resolved == Self.message("a [Image #2] b [File #3]", [Self.entry(2, Self.image), Self.entry(3, Self.file)]))
    }

    @Test func unnumberedImagesFallBackToTheirPositionAndGoLast() {
        let resolved = AttachmentResolution.resolve(Self.message("see", [
            AttachmentResolution.placeholder(Self.image.id, number: nil), AttachmentResolution.placeholder(Self.image2.id, number: nil),
        ]), index: Self.index, directory: Self.directory)
        #expect(resolved == Self.message("see", [Self.entry(1, Self.image), Self.entry(2, Self.image2)]))
    }

    @Test func orderIsFirstAppearanceOfEachToken() {
        let text = "[File #2: /home/projects/p/attachments/a/\(Self.file.id.rawValue)/log.txt] then [Image #1]"
        let resolved = AttachmentResolution.resolve(Self.message(text, [AttachmentResolution.placeholder(Self.image.id, number: 1)]), index: Self.index, directory: Self.directory)
        #expect(resolved == Self.message("[File #2] then [Image #1]", [Self.entry(2, Self.file), Self.entry(1, Self.image)]))
    }

    @Test func storeFilePathsBecomeTokensAgain() {
        let text = "read [File #2: /home/projects/p/attachments/a/\(Self.file.id.rawValue)/log.txt] please"
        #expect(AttachmentResolution.resolve(Self.message(text), index: Self.index, directory: Self.directory) == Self.message("read [File #2] please", [Self.entry(2, Self.file)]))
    }

    @Test func pathsOutsideTheStoreOrUnknownStayText() {
        let outside = "[File #2: /tmp/\(Self.file.id.rawValue)/log.txt]"
        #expect(AttachmentResolution.resolve(Self.message(outside), index: Self.index, directory: Self.directory) == Self.message(outside))
        let unknown = "[File #2: /home/projects/p/attachments/a/\(AttachmentID(hashing: Data("z".utf8)).rawValue)/z]"
        #expect(AttachmentResolution.resolve(Self.message(unknown), index: Self.index, directory: Self.directory) == Self.message(unknown))
        let traversal = "[File #2: /home/projects/p/attachments/a/../b/\(Self.file.id.rawValue)/log.txt]"
        #expect(AttachmentResolution.resolve(Self.message(traversal), index: Self.index, directory: Self.directory) == Self.message(traversal))
    }

    @Test(arguments: [
        "/home/projects/p/attachments/a//SHA/log.txt",
        "/home/projects/p/attachments/a/SHA//log.txt",
        "/home/projects/p/attachments/a/./SHA/log.txt",
        "/home/projects/p/attachments/a/SHA/./log.txt",
        "/home/projects/p/attachments/a/SHA/log.txt/",
        "/home/projects/p/attachments/a/SHA/..",
        "/home/projects/p/attachments/a2/SHA/log.txt",
        "/home/projects/p/attachments/a/SHA",
        "/home/projects/p/attachments/a/SHA/sub/log.txt",
    ])
    func malformedStorePathsStayText(template: String) {
        let text = "[File #2: \(template.replacingOccurrences(of: "SHA", with: Self.file.id.rawValue))]"
        #expect(AttachmentResolution.resolve(Self.message(text), index: Self.index, directory: Self.directory) == Self.message(text))
    }

    /// A real agent store directory holding `image` (`shot.png` and its converted sibling), an unrelated `other.png` and a
    /// dot file, `image2` (`two.png`), and a symlink `link.png` to `shot.png`.
    static func makeStore() throws -> (temp: TempDir, directory: URL) {
        let temp = try TempDir()
        let directory = temp.url.appending(path: "a", directoryHint: .isDirectory)
        for (info, names) in [(image, ["shot.png", ImageNormalizer.convertedName, "other.png", ".converted.png"]), (image2, ["two.png"])] {
            let sha = directory.appending(path: info.id.rawValue, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: sha, withIntermediateDirectories: true)
            for name in names { try Data("x".utf8).write(to: sha.appending(path: name)) }
        }
        let sha = directory.appending(path: image.id.rawValue, directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: sha.appending(path: "link.png"), withDestinationURL: sha.appending(path: "shot.png"))
        return (temp, directory)
    }

    /// What a path-naming provider's history yields for `path`: no placeholder (nil), or the resolved attachments.
    static func resolveImage(_ path: String, in directory: URL, aliases: [AttachmentID: AttachmentID] = [:]) -> [PromptAttachment]? {
        guard let placeholder = AttachmentResolution.pathPlaceholder(path, directory: directory, number: 1) else { return nil }
        let resolver = AttachmentResolver(index: index, directory: directory, aliases: aliases)
        guard case .userMessage(let message) = resolver.resolve(message("[Image #1]", [placeholder])) else { return nil }
        return message.attachments
    }

    @Test func aPathNamingAnAliasHashDirectoryYieldsNoPlaceholderAndAHashPlaceholderStillAliases() throws {
        let (temp, directory) = try Self.makeStore()
        defer { temp.remove() }
        let hash = AttachmentID(hashing: Data("sent bytes".utf8))
        let aliases = [hash: Self.image.id]
        #expect(Self.resolveImage("\(directory.path)/\(hash.rawValue)/x.png", in: directory, aliases: aliases) == nil)
        let resolver = AttachmentResolver(index: Self.index, directory: directory, aliases: aliases)
        let event = resolver.resolve(Self.message("[Image #1]", [AttachmentResolution.placeholder(hash, number: 1)]))
        #expect(event == Self.message("[Image #1]", [Self.entry(1, Self.image)]))
    }

    @Test func aPathPlaceholderIsKeptForTheEntrysOwnFileOrItsConvertedSibling() throws {
        let (temp, directory) = try Self.makeStore()
        defer { temp.remove() }
        let root = "\(directory.path)/\(Self.image.id.rawValue)"
        #expect(Self.resolveImage("\(root)/shot.png", in: directory) == [Self.entry(1, Self.image)])
        #expect(Self.resolveImage("\(root)/\(ImageNormalizer.convertedName)", in: directory) == [Self.entry(1, Self.image)])
        #expect(AttachmentResolution.pathPlaceholder("\(root)/shot.png", directory: directory, number: nil)?.info == nil)
    }

    @Test(arguments: [
        "/elsewhere/a/SHA/shot.png",
        "ROOT/../b/SHA/shot.png",
        "ROOT/SHA/missing.png",
        "ROOT/SHA/.converted.png",
        "ROOT/SHA/link.png",
        "ROOT/SHA/../SHA2/two.png",
        "ROOT/SHA2/shot.png",
        "ROOT/SHA//shot.png",
        "ROOT/SHA/shot.png/",
        "ROOT/SHA/sub/shot.png",
        "ROOT/SHA",
        "ROOT/SHA/",
        "ROOT/ffff/shot.png",
    ])
    func aPathPlaceholderOutsideTheAgentsStoreOrNamingNoRegularFileIsOmitted(template: String) throws {
        let (temp, directory) = try Self.makeStore()
        defer { temp.remove() }
        let path = template.replacingOccurrences(of: "ROOT", with: directory.path)
            .replacingOccurrences(of: "SHA2", with: Self.image2.id.rawValue).replacingOccurrences(of: "SHA", with: Self.image.id.rawValue)
        #expect(AttachmentResolution.pathPlaceholder(path, directory: directory, number: 1) == nil)
    }

    @Test func aPathPlaceholderIsNilWithoutADirectoryOrForAnotherOne() throws {
        let (temp, directory) = try Self.makeStore()
        defer { temp.remove() }
        let path = "\(directory.path)/\(Self.image.id.rawValue)/shot.png"
        #expect(AttachmentResolution.pathPlaceholder(path, directory: nil, number: 1) == nil)
        #expect(AttachmentResolution.pathPlaceholder(path, directory: temp.url.appending(path: "b"), number: 1) == nil)
        #expect(AttachmentResolution.pathPlaceholder(path, directory: directory, number: 1) != nil)
    }

    @Test func aStoreDirectoryWithATrailingSlashStillMatches() throws {
        let directory = try #require(URL(string: "file:///home/projects/p/attachments/a/"))
        let text = "[File #2: /home/projects/p/attachments/a/\(Self.file.id.rawValue)/log.txt]"
        #expect(AttachmentResolution.resolve(Self.message(text), index: Self.index, directory: directory) == Self.message("[File #2]", [Self.entry(2, Self.file)]))
    }

    static func stored(_ number: Int, _ info: AttachmentInfo) -> ResolvedAttachment {
        ResolvedAttachment(number: number, info: info, path: directory.appending(path: info.id.rawValue).appending(path: info.name))
    }

    /// The message a provider's history gives back for what `PromptSegments.parts` sent, resolved as a rebuild does.
    static func rebuilt(_ text: String, _ attachments: [ResolvedAttachment]) -> UserMessage? {
        var shown = ""
        var placeholders: [PromptAttachment] = []
        for part in PromptSegments.parts(text, attachments: attachments) {
            switch part {
            case .text(let string): shown += string
            case .image(let image): placeholders.append(AttachmentResolution.placeholder(image.info.id, number: AttachmentResolution.trailingTokenNumber(shown)))
            }
        }
        let event = message(shown, placeholders.isEmpty ? nil : placeholders)
        guard case .userMessage(let rebuilt) = AttachmentResolution.resolve(event, index: index, directory: directory) else { return nil }
        return rebuilt
    }

    @Test(arguments: [
        ("a [Image #2] b [File #1]", [1, 2]),
        ("hi", [2, 1]),
        ("", [1, 2]),
        ("only [Image #1] typed for a file", [1]),
        ("[Image #1][Image #1] twice", [1, 2]),
        ("gap [File #3]", [3]),
    ])
    func theLiveMessageReadsLikeTheRebuiltOne(text: String, numbers: [Int]) {
        let infos = [1: Self.file, 2: Self.image, 3: Self.image2]
        let attachments = numbers.map { Self.stored($0, infos[$0] ?? Self.image) }
        let rebuilt = Self.rebuilt(text, attachments)
        #expect(rebuilt?.text == PromptSegments.displayText(text, attachments: attachments))
        #expect(rebuilt?.attachments == PromptSegments.placed(text, attachments: attachments))
    }

    /// What Claude's transcript gives back for `turn` as `ClaudeAdapter.userMessage` sent it (text fragments joined, each
    /// image block a hash placeholder numbered by the token before it), resolved.
    static func rebuiltFromClaude(_ turn: TurnRequest) throws -> UserMessage? {
        let json = try #require(try JSONSerialization.jsonObject(with: ClaudeAdapter.userMessage(turn)) as? [String: Any])
        let blocks = try #require((json["message"] as? [String: Any])?["content"] as? [[String: Any]])
        var shown = ""
        var placeholders: [PromptAttachment] = []
        for block in blocks {
            if let text = block["text"] as? String { shown += text; continue }
            let base64 = try #require((block["source"] as? [String: Any])?["data"] as? String)
            let data = try #require(Data(base64Encoded: base64))
            placeholders.append(AttachmentResolution.placeholder(AttachmentID(hashing: data), number: AttachmentResolution.trailingTokenNumber(shown)))
        }
        guard case .userMessage(let rebuilt) = AttachmentResolution.resolve(message(shown, placeholders.isEmpty ? nil : placeholders), index: index, directory: directory)
        else { return nil }
        return rebuilt
    }

    /// The same for Codex's `turn/start` input (text items joined; a `localImage` would need a real file, and none is sent
    /// for an unpreparable image).
    static func rebuiltFromCodex(_ turn: TurnRequest) -> UserMessage? {
        let shown = CodexConnection.input(turn).compactMap { $0["text"]?.stringValue }.joined()
        guard case .userMessage(let rebuilt) = AttachmentResolution.resolve(message(shown), index: index, directory: directory) else { return nil }
        return rebuilt
    }

    @Test(arguments: ["see [Image #2] and [File #1]", "no token", "[Image #2]", "typed as a file [File #2] and [File #1]", "[File #2][Image #2]"])
    func anUnpreparableImageReadsLiveAsRebuiltOnBothProviders(text: String) throws {
        let image = ResolvedAttachment(number: 2, info: Self.image, path: Self.directory.appending(path: Self.image.id.rawValue).appending(path: Self.image.name),
                                       image: .unavailable)
        let attachments = [Self.stored(1, Self.file), image]
        let turn = TurnRequest(text: text, settings: nil, requestID: "r", attachments: attachments)
        let live = (PromptSegments.displayText(text, attachments: attachments), PromptSegments.placed(text, attachments: attachments))
        let claude = try Self.rebuiltFromClaude(turn)
        #expect(claude?.text == live.0)
        #expect(claude?.attachments == live.1)
        let codex = Self.rebuiltFromCodex(turn)
        #expect(codex?.text == live.0)
        #expect(codex?.attachments == live.1)
    }

    @Test func anImagePathTokenNamingTheConvertedSiblingResolves() {
        let text = "a [Image #3: /home/projects/p/attachments/a/\(Self.image.id.rawValue)/\(ImageNormalizer.convertedName)] b"
        #expect(AttachmentResolution.resolve(Self.message(text), index: Self.index, directory: Self.directory) == Self.message("a [Image #3] b", [Self.entry(3, Self.image)]))
    }

    @Test func aForeignOrDottedImagePathStaysText() {
        let sha = Self.image.id.rawValue
        for text in [
            "[Image #1: /tmp/\(sha)/shot.png]",
            "[Image #1: /home/projects/p/attachments/b/\(sha)/shot.png]",
            "[Image #1: /home/projects/p/attachments/a/\(sha)/.hidden.png]",
            "[Image #1: /home/projects/p/attachments/a/../a/\(sha)/shot.png]",
            "[Image #1: /home/projects/p/attachments/a/\(AttachmentID(hashing: Data("z".utf8)).rawValue)/shot.png]",
        ] {
            #expect(AttachmentResolution.resolve(Self.message(text), index: Self.index, directory: Self.directory) == Self.message(text))
        }
    }

    @Test func aBracketedNameCannotBreakTheToken() {
        let info = AttachmentInfo(id: Self.file.id, name: AttachmentFile.sanitisedName("a]b[c.txt"), kind: .file, mimeType: "text/plain", size: 3)
        let attachment = ResolvedAttachment(number: 1, info: info, path: Self.directory.appending(path: info.id.rawValue).appending(path: info.name))
        let resolved = AttachmentResolution.resolve(Self.message(PromptSegments.fileText(attachment)), index: [info.id: info], directory: Self.directory)
        #expect(resolved == Self.message("[File #1]", [Self.entry(1, info)]))
    }

    @Test func otherEventsPassThrough() {
        #expect(AttachmentResolution.resolve(.conversationCleared, index: Self.index, directory: Self.directory) == .conversationCleared)
    }
}
