import Foundation
import Testing
@testable import PercolatorUI

/// Which transcript links and code spans name a file (#477, ADR 0004), and the markdown rewrite that makes them clickable.
@Suite(.timeLimit(.minutes(1))) struct TranscriptFileLinksTests {
    // MARK: Link destinations

    @Test(arguments: [
        ("docs/spec.md", "docs/spec.md"),
        ("spec.md", "spec.md"),
        ("./spec.md", "./spec.md"),
        ("/tmp/cv.pdf", "/tmp/cv.pdf"),
        ("~/Downloads/cv.pdf", "~/Downloads/cv.pdf"),
        ("file:///tmp/shot.png", "/tmp/shot.png"),
        ("FILE:///tmp/shot.png", "/tmp/shot.png"),
        ("file://localhost/tmp/shot.png", "/tmp/shot.png"),
        ("docs/my%20spec.md", "docs/my spec.md"),
        ("docs/my spec.md", "docs/my spec.md"),
        ("percolator-file:docs/a.md", "docs/a.md"),
        ("percolator-file:/tmp/a%20b.png", "/tmp/a b.png"),
        ("docs/spec.md#section", "docs/spec.md"),
        ("Sources/Foo.swift:42", "Sources/Foo.swift"),
        ("Sources/Foo.swift:42:7", "Sources/Foo.swift"),
        ("Makefile:12", "Makefile"),
        ("build.sh", "build.sh"),
        ("notes.txt", "notes.txt")
    ])
    func pathDestinationsAreFiles(destination: String, path: String) {
        #expect(TranscriptFileLinks.path(ofDestination: destination) == path)
    }

    @Test(arguments: [
        "https://example.com/a.md", "http://example.com/a.png", "HTTPS://example.com", "mailto:a@example.com",
        "data:image/png;base64,AAAA", "percolator://session?id=h:1", "#section", "", "  ",
        "../secret.md", "docs/../../etc/passwd", "/tmp/../etc/passwd", "~root/.ssh/id", "~", "file://otherhost/tmp/a.png",
        "file:///", "a\u{0}b.md", "www.example.com/guide", "example.com", "docs.github.com/en/actions", "tool.sh/install",
        "?q=1", "WWW.Example.org"
    ])
    func otherDestinationsAreNotFiles(destination: String) {
        #expect(TranscriptFileLinks.path(ofDestination: destination) == nil)
    }

    @Test func clickedURLsResolveLikeTheirDestinations() {
        #expect(TranscriptFileLinks.path(ofLink: URL(string: "docs/spec.md")!) == "docs/spec.md")
        #expect(TranscriptFileLinks.path(ofLink: URL(string: "/tmp/a%20b.pdf")!) == "/tmp/a b.pdf")
        #expect(TranscriptFileLinks.path(ofLink: URL(string: "file:///tmp/a.png")!) == "/tmp/a.png")
        #expect(TranscriptFileLinks.path(ofLink: TranscriptFileLinks.url(forPath: "/tmp/a b(1).png")!) == "/tmp/a b(1).png")
        #expect(TranscriptFileLinks.path(ofLink: TranscriptFileLinks.url(forPath: "~/x/y.md")!) == "~/x/y.md")
        #expect(TranscriptFileLinks.path(ofLink: URL(string: "https://example.com/a.md")!) == nil)
        #expect(TranscriptFileLinks.path(ofLink: URL(string: "#top")!) == nil)
        #expect(TranscriptFileLinks.path(ofLink: URL(string: "../a.md")!) == nil)
    }

    // MARK: Code spans

    @Test(arguments: [
        ("docs/spec.md", "docs/spec.md"),
        ("apps/mac/AGENTS.md", "apps/mac/AGENTS.md"),
        ("./README.md", "./README.md"),
        ("/tmp/cv.pdf", "/tmp/cv.pdf"),
        ("~/Downloads/shot.png", "~/Downloads/shot.png"),
        ("Sources/App/Main.swift:42", "Sources/App/Main.swift"),
        ("Sources/App/Main.swift:42:7", "Sources/App/Main.swift"),
        ("src/thing.weird1", "src/thing.weird1"),
        (" docs/spec.md ", "docs/spec.md"),
        ("src/foo.test.ts", "src/foo.test.ts"),
        ("src/a.h", "src/a.h"),
        ("logs/app.log", "logs/app.log")
    ])
    func pathLikeCodeSpansAreFiles(code: String, path: String) {
        #expect(TranscriptFileLinks.codeSpanPath(code) == path)
    }

    @Test(arguments: [
        "ProtocolVersion.current", "Session.git", "os.log.foo", "swift build", "git status --short", "docs/spec",
        "src/", "1.2.3", "v1.2", ".gitignore", "src/.env", "https://example.com/a.md", "file:///tmp/a.png",
        "-flag.md", "../up.md", "a/../../b.md", "~root/a.md", "foo(a.md)", "$HOME/a.md", "*.swift", "a.md,b.md",
        "example.com", "", "src/a.toolongextension", "a.b_c", "console.log", "mutex.lock", "event.key", "rect.h", "os.log",
        "self.m", "x.c",
        // A bare name (#821): the file may sit anywhere in the workspace, so a root-relative link would open "not found".
        "README.md", "Package.swift", "TranscriptTable.swift", "TranscriptTable+Layouts.swift", "Main.swift:12", "foo.test.ts"
    ])
    func otherCodeSpansAreNotFiles(code: String) {
        #expect(TranscriptFileLinks.codeSpanPath(code) == nil)
    }

    // MARK: Rewrite

    @Test func textWithoutCandidatesComesBackUnchanged() {
        let text = "Hello **world**. Nothing to link here.\n\n- a\n- b"
        #expect(TranscriptFileLinks.rewrite(text) == text)
    }

    @Test func pathCodeSpansBecomeLinksOthersStayCode() {
        let rewritten = TranscriptFileLinks.rewrite("See `docs/spec.md` and `swift build`.")
        #expect(rewritten == "See [`docs/spec.md`](percolator-file:docs/spec.md) and `swift build`.")
    }

    @Test func aCodeSpanWithALineSuffixLinksTheFileAndKeepsItsText() {
        #expect(TranscriptFileLinks.rewrite("At `App/Main.swift:12`.") == "At [`App/Main.swift:12`](percolator-file:App/Main.swift).")
    }

    @Test func bareFileNamesStayCodeWhileFullPathsLink() {
        let text = "**Files:** `TranscriptTable.swift` (`applyRows`/`commit`), `TranscriptTable+Layouts.swift`, "
            + "`TranscriptRetargetTests.swift`, `docs/internals/transcript-layout.md`"
        #expect(TranscriptFileLinks.rewrite(text) == "**Files:** `TranscriptTable.swift` (`applyRows`/`commit`), "
            + "`TranscriptTable+Layouts.swift`, `TranscriptRetargetTests.swift`, "
            + "[`docs/internals/transcript-layout.md`](percolator-file:docs/internals/transcript-layout.md)")
    }

    @Test func anExplicitLinkToABareNameStillLinks() {
        #expect(TranscriptFileLinks.rewrite("[readme](README.md)") == "[readme](percolator-file:README.md)")
    }

    @Test func pathLinksGetTheFileSchemeWebLinksStay() {
        let rewritten = TranscriptFileLinks.rewrite("[spec](docs/spec.md \"title\") and [site](https://example.com) and [cv](</tmp/my cv.pdf>)")
        #expect(rewritten == "[spec](percolator-file:docs/spec.md) and [site](https://example.com) and [cv](percolator-file:/tmp/my%20cv.pdf)")
    }

    @Test func aLinkWithALineSuffixOpensTheFile() {
        #expect(TranscriptFileLinks.rewrite("[Foo.swift:42](Sources/Foo.swift:42)") == "[Foo.swift:42](percolator-file:Sources/Foo.swift)")
    }

    @Test func webLinksWithoutASchemeStay() {
        let text = "[docs](www.example.com/guide) and [site](example.com)"
        #expect(TranscriptFileLinks.rewrite(text) == text)
    }

    /// An autolink has no `](…)` tail: it stays as written (a click still opens the file through `path(ofLink:)`).
    @Test func autolinksStayAsWritten() {
        let text = "See <file:///tmp/shot.png> now"
        #expect(TranscriptFileLinks.rewrite(text) == text)
        #expect(TranscriptFileLinks.path(ofLink: URL(string: "file:///tmp/shot.png")!) == "/tmp/shot.png")
    }

    @Test func anEmptyLabelPathLinkIsRewritten() {
        #expect(TranscriptFileLinks.rewrite("[](a.md)") == "[](percolator-file:a.md)")
    }

    @Test func codeInsideALinkIsNotLinkedAgain() {
        let text = "[`docs/spec.md`](https://example.com/spec)"
        #expect(TranscriptFileLinks.rewrite(text) == text)
    }

    @Test func pathImagesGetTheFileSchemeWebImagesStay() {
        let rewritten = TranscriptFileLinks.rewrite("![The shot](shots/a.png)\n\n![remote](https://example.com/a.png)\n\n![](/tmp/b.png)")
        #expect(rewritten == "![The shot](percolator-file:shots/a.png)\n\n![remote](https://example.com/a.png)\n\n![](percolator-file:/tmp/b.png)")
    }

    @Test func anImageInsideAPathLinkRewritesBoth() {
        #expect(TranscriptFileLinks.rewrite("[![a](a.png)](a.png)") == "[![a](percolator-file:a.png)](percolator-file:a.png)")
    }

    @Test func altTextBracketsAreEscaped() {
        #expect(TranscriptFileLinks.rewrite("![a \\[1\\]](a.png)") == "![a \\[1\\]](percolator-file:a.png)")
    }

    @Test func fencedCodeIsNeverTouched() {
        let text = "```\n`docs/spec.md` [x](a.md) ![y](b.png)\n```"
        #expect(TranscriptFileLinks.rewrite(text) == text)
    }

    @Test func multibyteTextBeforeAnEditKeepsOffsets() {
        #expect(TranscriptFileLinks.rewrite("Café ☕️ — `a/b.md` · ![ü](ü.png)") == "Café ☕️ — [`a/b.md`](percolator-file:a/b.md) · ![ü](percolator-file:%C3%BC.png)")
    }

    @Test func pathsInsideTableCellsAreRewritten() {
        let rewritten = TranscriptFileLinks.rewrite("| file | note |\n|---|---|\n| `docs/a.md` | x |")
        #expect(rewritten == "| file | note |\n|---|---|\n| [`docs/a.md`](percolator-file:docs/a.md) | x |")
    }

    @Test func crlfTextIsNormalised() {
        #expect(TranscriptFileLinks.rewrite("a\r\n`b/c.md`") == "a\n[`b/c.md`](percolator-file:b/c.md)")
    }

    @Test func rewrittenLinksAndImagesRoundTripToTheirPaths() {
        let path = "/tmp/a b(1)#.png"
        let url = TranscriptFileLinks.url(forPath: path)!
        #expect(url.scheme == TranscriptFileLinks.scheme)
        #expect(TranscriptFileLinks.path(ofLink: url) == path)
        #expect(TranscriptFileLinks.path(ofDestination: url.absoluteString) == path)
    }

    // MARK: Bare spaces (#1664)

    @Test(arguments: [
        ("![New card](/Users/me/Table For Four/ptr-04/ramen-final.png)", "![New card](percolator-file:/Users/me/Table%20For%20Four/ptr-04/ramen-final.png)"),
        ("[spec](docs/my spec.md:12)", "[spec](percolator-file:docs/my%20spec.md)"),
        ("![](my shot.png)", "![](percolator-file:my%20shot.png)"),
        ("[a](file:///tmp/a b.pdf)", "[a](percolator-file:/tmp/a%20b.pdf)"),
        ("[a](docs/my file.md \"Title\")", "[a](percolator-file:docs/my%20file.md)"),
        ("![a](/tmp/Shot (1) b.png)", "![a](percolator-file:/tmp/Shot%20%281%29%20b.png)"),
        ("![a](/tmp/a _b_ *c*.png), then", "![a](percolator-file:/tmp/a%20_b_%20*c*.png), then"),
        ("[![a](/t/a b.png)](/t/a b.png)", "[![a](percolator-file:/t/a%20b.png)](percolator-file:/t/a%20b.png)"),
        ("é ![a](/t/a b.png) `x/y.md` ![c](/t/c d.png)",
         "é ![a](percolator-file:/t/a%20b.png) [`x/y.md`](percolator-file:x/y.md) ![c](percolator-file:/t/c%20d.png)"),
        ("![a](/t/Shot \\(1\\) b.png)", "![a](percolator-file:/t/Shot%20%281%29%20b.png)"),
        ("![a](/t/Table\\ For/x.png)", "![a](percolator-file:/t/Table%20For/x.png)"),
        ("- one\n  two ![a](/t/a b.png)", "- one\n  two ![a](percolator-file:/t/a%20b.png)"),
        ("| a |\n|---|\n| [x](/t/a b.md) |", "| a |\n|---|\n| [x](percolator-file:/t/a%20b.md) |"),
        ("[see [spec](docs/a.md)](/t/my file.md)", "[see [spec](percolator-file:docs/a.md)](/t/my file.md)"),
        ("<!--\n![a](/t/a b.png) -->\n\n`docs/x.md`", "<!--\n![a](/t/a b.png) -->\n\n[`docs/x.md`](percolator-file:docs/x.md)"),
        ("[`a b`](/t/a b.md)", "[`a b`](percolator-file:/t/a%20b.md)"),
        ("- ![a](/t/a b.png)\n\n> [b](/t/b c.md)", "- ![a](percolator-file:/t/a%20b.png)\n\n> [b](percolator-file:/t/b%20c.md)"),
    ])
    func aLocalPathWithBareSpacesLinks(markdown: String, rewritten: String) {
        #expect(TranscriptFileLinks.rewrite(markdown) == rewritten)
    }

    @Test(arguments: [
        "`![a](/t/a b.png)`", "```\n![a](/t/a b.png)\n```", "    ![a](/t/a b.png)", "<div>\n![a](/t/a b.png)\n</div>",
        "![a](https://example.com/a b.png)", "[a](example.com/a b.png)", "[a](see the notes)", "call[i](x, y.z)",
        "[1](see docs/foo.md)", "[1](see notes.md)", "handlers[i](req, res.json)", "f[i](a / b.count)", "f[i](a/b, c.json)",
        "[a](see https://example.com/x.md)", "\\[a](/t/a b.png)", "a](/t/a b.png)", "[a](/t/a\nb.png)", "[a](../a b.png)",
        "[a](https://example.com \"my file.md\")",
    ])
    func otherTextWithSpacesStaysAsWritten(markdown: String) {
        #expect(TranscriptFileLinks.rewrite(markdown) == markdown)
    }

    @Test func anImageWithBareSpacesDraws() {
        #expect(TranscriptFileLinks.imagePaths(in: "Done:\n\n![New](/t/Table For Four/a.png)") == ["/t/Table For Four/a.png"])
    }

    // MARK: Estimator

    @Test func imagesPerLineCountOnlyFileImages() {
        #expect(TranscriptFileLinks.fileImages(inLine: "![a](a.png) text ![b](/tmp/b.png)") == 2)
        #expect(TranscriptFileLinks.fileImages(inLine: "![a](https://example.com/a.png)") == 0)
        #expect(TranscriptFileLinks.fileImages(inLine: "no images [a](a.png)") == 0)
        #expect(TranscriptFileLinks.fileImages(inLine: "![a](<my shot.png>)") == 1)
    }
}
