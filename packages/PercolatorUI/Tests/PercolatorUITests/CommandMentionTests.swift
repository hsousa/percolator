import Testing

@testable import PercolatorUI

/// #1712: which `/words` of a prompt read as commands, and which of them are tinted.
@Suite(.timeLimit(.minutes(1))) struct CommandMentionTests {
    private func found(_ text: String) -> [String] {
        CommandMention.all(in: text, outside: ComposerMarkdownStyle.scan(text).code).map { mention in
            let units = Array(text.utf16)[mention.range]
            #expect(String(decoding: units, as: UTF16.self) == "/" + mention.mark.name, "the range is the slash and the name")
            if mention.mark.isFirstWord { #expect(mention.range.lowerBound == 0) }
            return mention.mark.name
        }
    }

    @Test(arguments: [
        ("/ptr:done", ["ptr:done"]), ("run /ptr:done now", ["ptr:done"]), ("a\n/b-c d_e", ["b-c"]),
        ("(/x), then “/y”.", ["x", "y"]), ("run /x: now", ["x"]), ("**/x** _/y_", ["x", "y"]), ("👩‍👩‍👧 /é!", ["é"]),
        ("/x /y", ["x", "y"]),
    ]) func commandsAreFound(_ text: String, _ names: [String]) {
        #expect(found(text) == names)
    }

    @Test(arguments: [
        "", "/", "a/b", "and/or", "/usr/bin", "//x", "/1", "/-x", "https://a.b/c", "/x.swift", "`/x`", "```\n/x\n```", "/x/", "/x'y",
        "/x=1",
    ]) func pathsAndCodeAreNot(_ text: String) {
        #expect(found(text).isEmpty)
    }

    /// `/clear,` is sent as a prompt (`SlashCommandRouter` reads the whole first word), so it isn't one of the composer's own.
    @Test(arguments: [("/clear", true), ("/clear now", true), ("/clear\nnow", true), ("/clear, now", false), ("/clear.", false),
                      ("**/clear**", false), (" /clear", false)])
    func aFirstWordIsTheCommandAlone(_ text: String, _ isFirstWord: Bool) throws {
        #expect(try #require(CommandMention.all(in: text).first).mark == .init(name: "clear", isFirstWord: isFirstWord))
    }

    @Test func aListedCommandIsKnownAnywhereAndABuiltInOnlyFirst() {
        let known = KnownCommands(names: ["ptr:done", "clear"], builtIn: ["model"])
        #expect(known.contains(.init(name: "ptr:done", isFirstWord: false)))
        #expect(!known.contains(.init(name: "PTR:done", isFirstWord: true)), "the provider's match exactly")
        #expect(!known.contains(.init(name: "nope", isFirstWord: true)))
        #expect(known.contains(.init(name: "Model", isFirstWord: true)))
        #expect(!known.contains(.init(name: "model", isFirstWord: false)))
        #expect(known.contains(.init(name: "clear", isFirstWord: true)))
        #expect(!known.contains(.init(name: "clear", isFirstWord: false)), "listed too, still the composer's own")
        #expect(!known.contains(.init(name: "fork", isFirstWord: true)), "not offered here")
    }
}
