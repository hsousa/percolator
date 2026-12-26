import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct IconResolverTests {
    @Test func nilAndSymbolMapping() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let resolver = IconResolver()
        #expect(resolver.resolve(nil, root: f.root).resolved == nil)
        #expect(resolver.resolve(.symbol("star"), root: f.root).resolved == .symbol("star"))
        #expect(resolver.resolve(.symbol("star"), root: nil).resolved == .symbol("star"))
    }

    @Test func anEmojiResolvesOnlyWhenItIsOne() {
        #expect(IconResolver().resolve(.emoji("🚀"), root: nil).resolved == .emoji("🚀"))
        let refused = IconResolver().resolve(.emoji("no"), root: nil)
        #expect(refused.resolved == nil && refused.issues.count == 1)
    }

    /// A symbol from a config file follows `project.updateSetting`'s rule: non-empty, ≤128 UTF-8 bytes, no controls.
    @Test(arguments: ["", String(repeating: "a", count: 129), "star\u{0007}", "line\nbreak"])
    func anInvalidSymbolIsNilWithAnIssue(name: String) {
        let out = IconResolver().resolve(.symbol(name), root: nil)
        #expect(out.resolved == nil)
        #expect(out.issues.count == 1)
        #expect(out.issues.first?.message.contains("appearance.icon") == true)
        #expect(!IconSymbolRule.isValid(name))
    }

    @Test func theLongestValidSymbolResolves() {
        let name = String(repeating: "a", count: IconSymbolRule.maxBytes)
        #expect(IconResolver().resolve(.symbol(name), root: nil).resolved == .symbol(name))
    }

    @Test func imageResolvesWithToken() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let url = try f.write("logo.png", bytes: 12)
        let mtime = try #require(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let ms = Int64((mtime.timeIntervalSince1970 * 1000).rounded(.down))
        let out = IconResolver().resolve(.image("logo.png"), root: f.root)
        #expect(out.resolved == .image(path: "logo.png", token: "logo.png:\(ms):12"))
        #expect(out.issues.isEmpty)
    }

    @Test func vanishedImageIsNilWithIssue() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let out = IconResolver().resolve(.image("gone.png"), root: f.root)
        #expect(out.resolved == nil)
        #expect(out.issues.count == 1)
        #expect(IconResolver().resolve(.image("logo.png"), root: nil).resolved == nil)
    }

    @Test func tokenChangesWithSizeOrMtime() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let url = try f.write("logo.png", bytes: 12)
        let resolver = IconResolver()
        let first = resolver.resolve(.image("logo.png"), root: f.root).resolved
        try f.write("logo.png", bytes: 13)
        let second = resolver.resolve(.image("logo.png"), root: f.root).resolved
        #expect(first != second)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)
        let third = resolver.resolve(.image("logo.png"), root: f.root).resolved
        #expect(third != second)
    }
}
