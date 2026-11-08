import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct HTMLHeadParserTests {
    private func head(_ inner: String) -> String { "<html><head>\(inner)</head><body></body></html>" }

    /// CPU time `body` takes on this thread: unlike wall time it doesn't grow on a loaded lane, so a linear-time bound
    /// still catches a quadratic parse without flaking.
    private func cpuTime(_ body: () -> Void) -> Duration {
        func now() -> Duration {
            var spec = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec)
            return .seconds(spec.tv_sec) + .nanoseconds(spec.tv_nsec)
        }
        let start = now()
        body()
        return now() - start
    }

    @Test func ogTitleBeatsTitle() {
        let html = head("<title>Plain</title><meta property=\"og:title\" content=\"OG\">")
        #expect(HTMLHeadParser.parse(html).title == "OG")
    }

    @Test func twitterTitleBeatsTitleWhenNoOG() {
        let html = head("<title>Plain</title><meta name=\"twitter:title\" content=\"TW\">")
        #expect(HTMLHeadParser.parse(html).title == "TW")
    }

    @Test func titleFallbackCollapsesWhitespace() {
        #expect(HTMLHeadParser.parse(head("<title>\n  Hello \n  world  </title>")).title == "Hello world")
    }

    @Test func descriptionSiteNameAuthor() {
        let html = head("""
        <meta name="description" content="plain desc">
        <meta property="og:description" content="og desc">
        <meta property="og:site_name" content="Site">
        <meta name="author" content="Ann">
        """)
        let meta = HTMLHeadParser.parse(html)
        #expect(meta.description == "og desc")
        #expect(meta.siteName == "Site")
        #expect(meta.author == "Ann")
        #expect(HTMLHeadParser.parse(head("<meta name=\"description\" content=\"plain desc\">")).description == "plain desc")
        #expect(HTMLHeadParser.parse(head("<meta property=\"article:author\" content=\"Bo\">")).author == "Bo")
    }

    @Test(arguments: [
        "<meta content=\"X\" property=\"og:title\">",
        "<meta property='og:title' content='X'>",
        "<meta property=og:title content=X>",
        "<META PROPERTY=\"OG:TITLE\" CONTENT=\"X\">",
        "<meta property=\"og:title\" content=\"X\" />",
    ])
    func attributeForms(_ tag: String) {
        #expect(HTMLHeadParser.parse(head(tag)).title == "X")
    }

    @Test func decodesEntities() {
        let html = head("<title>a &amp; b &lt;c&gt; &quot;d&quot; &#39;e&#39; &#x27;f&#x27; g&nbsp;h&hellip; &foo;</title>")
        #expect(HTMLHeadParser.parse(html).title == "a & b <c> \"d\" 'e' 'f' g h… &foo;")
    }

    @Test func stopsAtHeadEnd() {
        let html = "<head><meta property=\"og:site_name\" content=\"S\"></head><body><title>Late</title></body>"
        let meta = HTMLHeadParser.parse(html)
        #expect(meta.title == nil)
        #expect(meta.siteName == "S")
    }

    @Test func headEndCaseInsensitive() {
        #expect(HTMLHeadParser.parse("<HEAD><title>A</title></HEAD><title>B</title>").title == "A")
    }

    @Test func parsesWithoutHeadEnd() {
        #expect(HTMLHeadParser.parse("<title>T</title><meta name=\"author\" content=\"A\">").author == "A")
    }

    @Test func ignoresScriptStyleCommentContent() {
        let html = head("""
        <script>var s = "<title>Script</title>";</script>
        <style>/* <title>Style</title> */</style>
        <!-- <title>Comment</title> <meta property="og:title" content="Hidden"> -->
        <title>Real</title>
        """)
        #expect(HTMLHeadParser.parse(html).title == "Real")
    }

    @Test func titleCappedAt200() {
        let title = HTMLHeadParser.parse(head("<title>\(String(repeating: "a", count: 500))</title>")).title
        #expect((title?.count ?? 0) <= 200)
        #expect(title?.hasSuffix("…") == true)
    }

    @Test func descriptionCappedAt300OnWordBoundary() throws {
        let words = Array(repeating: "word", count: 200).joined(separator: " ")
        let desc = try #require(HTMLHeadParser.parse(head("<meta name=\"description\" content=\"\(words)\">")).description)
        #expect(desc.count <= 300)
        #expect(desc.hasSuffix("…"))
        #expect(!desc.dropLast().hasSuffix(" "))
    }

    @Test func emptyTitleIsNil() {
        #expect(HTMLHeadParser.parse(head("<title> </title>")).title == nil)
        #expect(HTMLHeadParser.parse(head("<meta name=\"description\" content=\"  \">")).description == nil)
    }

    @Test func declaredCharsets() {
        #expect(HTMLHeadParser.declaredCharset(in: Data("<meta charset=\"iso-8859-1\">".utf8)) == .isoLatin1)
        #expect(HTMLHeadParser.declaredCharset(in: Data("<meta charset=utf-8>".utf8)) == .utf8)
        #expect(HTMLHeadParser.declaredCharset(in: Data("<META CHARSET='UTF-8'/>".utf8)) == .utf8)
        let http = "<meta http-equiv=\"Content-Type\" content=\"text/html; charset=windows-1252\">"
        #expect(HTMLHeadParser.declaredCharset(in: Data(http.utf8)) == .windowsCP1252)
        #expect(HTMLHeadParser.declaredCharset(in: Data("<title>x</title>".utf8)) == nil)
        #expect(HTMLHeadParser.declaredCharset(in: Data("<meta charset=\"bogus-9\">".utf8)) == nil)
    }

    @Test func charsetOnlyInFirst1024Bytes() {
        let padded = String(repeating: " ", count: 1100) + "<meta charset=\"iso-8859-1\">"
        #expect(HTMLHeadParser.declaredCharset(in: Data(padded.utf8)) == nil)
    }

    @Test func titleCapCutsOnWordBoundary() throws {
        let words = Array(repeating: "word", count: 100).joined(separator: " ")
        let title = try #require(HTMLHeadParser.parse(head("<title>\(words)</title>")).title)
        #expect(title.count <= 200)
        #expect(title.hasSuffix("…"))
        #expect(!title.dropLast().hasSuffix(" "))
        #expect(!title.dropLast().hasSuffix("wor"))
    }

    @Test func titleKeepsMarkdownCharacters() {
        #expect(HTMLHeadParser.parse(head("<title>C# *guide* _x_</title>")).title == "C# *guide* _x_")
    }

    @Test(arguments: ["&#xD800;", "&#9999999;", "&#0;", "&#x110000;"])
    func invalidNumericEntitiesStayText(_ entity: String) {
        #expect(HTMLHeadParser.parse(head("<title>a\(entity)b</title>")).title == "a\(entity)b")
    }

    @Test func extraNamedEntities() {
        let html = head("<title>&apos;x&apos; a&ndash;b c&mdash;d &lsquo;e&rsquo; &ldquo;f&rdquo; &copy;</title>")
        #expect(HTMLHeadParser.parse(html).title == "'x' a–b c—d ‘e’ “f” ©")
    }

    @Test func httpEquivWithoutCharsetIsNil() {
        let tag = "<meta http-equiv=\"Content-Type\" content=\"text/html\">"
        #expect(HTMLHeadParser.declaredCharset(in: Data(tag.utf8)) == nil)
    }

    @Test func headEndInsideScriptDoesNotTruncate() {
        let html = "<head><script>var s = '</head>';</script><!-- </head> --><title>Real</title></head><title>No</title>"
        #expect(HTMLHeadParser.parse(html).title == "Real")
    }

    @Test(arguments: [
        "<title>", "<meta ", "<script>", "<!--", "<style>", "<meta content=\"", "<title><meta ", "<meta a='", "<meta a=b ",
    ])
    func hostileInputIsLinear(_ unit: String) {
        let html = String(repeating: unit, count: 512 * 1024 / unit.utf8.count)
        let elapsed = cpuTime {
            _ = HTMLHeadParser.parse(html)
            _ = HTMLHeadParser.declaredCharset(in: Data(html.utf8))
        }
        #expect(elapsed < .seconds(1))
    }

    @Test func benignLargeBodyIsFast() {
        let html = String(repeating: "<div>x</div>", count: 512 * 1024 / 12)
        #expect(cpuTime { _ = HTMLHeadParser.parse(html) } < .seconds(1))
    }

    @Test func tagsAfterOversizedTagStillParse() {
        let big = "<meta name=\"x\" content=\"" + String(repeating: "a", count: 10_000) + "\">"
        #expect(HTMLHeadParser.parse(head(big + "<title>T</title>")).title == "T")
    }
}
