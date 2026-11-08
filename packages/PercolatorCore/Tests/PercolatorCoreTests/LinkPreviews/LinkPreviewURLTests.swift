import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct LinkPreviewURLTests {
    @Test func normalizesSchemeHostAndFragment() throws {
        #expect(try LinkPreviewURL.normalized("HTTPS://GitHub.COM/a/B?x=1#frag").absoluteString == "https://github.com/a/B?x=1")
    }

    @Test(arguments: ["ftp://x.com/a", "file:///etc/passwd", "javascript:alert(1)", "https://user:pw@x.com/", "https:///nohost", "not a url"])
    func rejects(_ raw: String) {
        do {
            _ = try LinkPreviewURL.normalized(raw)
            Issue.record("accepted \(raw)")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
        } catch {
            Issue.record("wrong error \(error)")
        }
    }

    @Test func rejectsOverlongURL() {
        let raw = "https://x.com/" + String(repeating: "a", count: 2048)
        do {
            _ = try LinkPreviewURL.normalized(raw)
            Issue.record("accepted")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
        } catch {
            Issue.record("wrong error \(error)")
        }
    }

    @Test func acceptsURLAtTheLimit() throws {
        let prefix = "https://x.com/"
        let raw = prefix + String(repeating: "a", count: LinkPreviewURL.maxBytes - prefix.utf8.count)
        #expect(try LinkPreviewURL.normalized(raw).host == "x.com")
    }
}
