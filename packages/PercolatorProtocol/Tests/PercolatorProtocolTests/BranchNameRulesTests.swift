import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct BranchNameRulesTests {
    @Test(arguments: ["feature/x-1", "fix_it", "v1.2", "ünï", "a/b/c", "a.b", "x@y", "release-1.0.0", "日本語", "a{b", "@x", "x/HEAD", "head", "HEAD2", "a\u{a0}b", "a\u{2003}b", "a\u{3000}b", "a\u{85}b"])
    func validNamesPass(name: String) {
        #expect(BranchNameRules.violation(name) == nil)
    }

    @Test(arguments: [
        ("", BranchNameRules.Violation.empty),
        ("-x", .leadingDash),
        ("--force", .leadingDash),
        ("bad name", .whitespace),
        ("tab\tname", .controlCharacter),
        ("nl\nname", .controlCharacter),
        ("del\u{7f}x", .controlCharacter),
        ("nul\u{1}x", .controlCharacter),
        ("a~b", .forbiddenCharacter("~")),
        ("a^b", .forbiddenCharacter("^")),
        ("a:b", .forbiddenCharacter(":")),
        ("a?b", .forbiddenCharacter("?")),
        ("a*b", .forbiddenCharacter("*")),
        ("a[b", .forbiddenCharacter("[")),
        ("a\\b", .forbiddenCharacter("\\")),
        ("a..b", .doubleDot),
        ("a@{b", .atBrace),
        ("@", .justAt),
        ("HEAD", .head),
        ("/a", .leadingOrTrailingSlash),
        ("a/", .leadingOrTrailingSlash),
        ("a//b", .doubleSlash),
        (".a", .componentStartsWithDot),
        ("a/.b", .componentStartsWithDot),
        ("x.lock", .componentEndsWithLock),
        ("x.lock/y", .componentEndsWithLock),
        ("a.", .trailingDot),
    ])
    func invalidNamesReportTheirRule(name: String, expected: BranchNameRules.Violation) {
        #expect(BranchNameRules.violation(name) == expected)
    }

    @Test func everyViolationHasAMessage() {
        for name in ["", "-x", "a b", "a\u{1}", "a~", "a..b", "a@{", "@", "HEAD", "/a", "a//b", ".a", "a.lock", "a."] {
            #expect(BranchNameRules.violation(name)?.description.isEmpty == false)
        }
    }

    @Test func invalidBranchNameCodeRoundTrips() throws {
        let error = ProtocolError(code: .invalidBranchName, message: "m")
        let data = try PercolatorJSON.encoder().encode(error)
        #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: data) == error)
        #expect(String(decoding: data, as: UTF8.self).contains("invalidBranchName"))
    }
}
