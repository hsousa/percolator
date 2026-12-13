import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Collects what a mirror writes back to its PTY.
private final class Replies: Sendable {
    private let bytes = Mutex(Data())
    var target: @Sendable (Data) -> Void { { data in self.bytes.withLock { $0.append(data) } } }
    var text: String { bytes.withLock { String(decoding: $0, as: UTF8.self) } }
}

/// The #336 conformance streams (`PercolatorUI` `TerminalFixtures`), as a restore replays them: Claude's Ink redraws,
/// vim's alternate screen with its modes, wide and combining graphemes.
enum TerminalMirrorFixtures {
    static let esc = "\u{1B}"
    static let streams: [String] = [
        "\(esc)[?2004h\(esc)[?1004h\(esc)[?25l",
        "\(esc)[?2026h\(esc)[38;2;215;119;87m✻\(esc)[39m \(esc)[1mWelcome\(esc)[22m\r\n\(esc)[2m> \(esc)[22mhello\r\n\(esc)[?2026l",
        "\(esc)[?2026h\(esc)[2K\(esc)[1A\(esc)[2K\(esc)[G\(esc)[38;2;215;119;87m✻\(esc)[39m \(esc)[1mThinking…\(esc)[22m\r\n\(esc)[?2026l",
        "a界b👍e\u{301}!\r\n",
        "$ vim notes.txt\r\n",
        "\(esc)[?1049h\(esc)[?1h\(esc)=\(esc)[H\(esc)[2Jhello vim",
        (2...9).map { "\(esc)[\($0);1H\(esc)[94m~\(esc)[39m" }.joined(),
        "\(esc)[10;1H\(esc)[7m\"notes.txt\" 1L, 10B\(esc)[27m\(esc)[1;1H",
    ]
    static var bytes: Data { Data(streams.joined().utf8) }
}

@Suite(.timeLimit(.minutes(1))) struct TerminalMirrorTests {
    static let esc = "\u{1B}"

    fileprivate static func mirror(columns: UInt16 = 80, rows: UInt16 = 24) throws -> (TerminalMirror, Replies) {
        let mirror = try TerminalMirror(columns: columns, rows: rows, theme: .default)
        let replies = Replies()
        mirror.setReplyTarget(replies.target)
        return (mirror, replies)
    }

    @Test func answersAQueryOnlyWhenAnswering() async throws {
        let (mirror, replies) = try Self.mirror()
        mirror.feed(Data("\(Self.esc)[c".utf8), answering: false)
        await mirror.drained()
        #expect(replies.text.isEmpty)
        mirror.feed(Data("\(Self.esc)[c".utf8), answering: true)
        await mirror.drained()
        #expect(replies.text == "\(Self.esc)[?62;22c")
    }

    @Test func xtversionNamesPercolator() async throws {
        let (mirror, replies) = try Self.mirror()
        mirror.feed(Data("\(Self.esc)[>q".utf8), answering: true)
        await mirror.drained()
        #expect(replies.text == "\(Self.esc)P>|Percolator \(PercolatorCoreVersion.current)\(Self.esc)\\")
    }

    /// Output that arrives before the process is known (its first bytes race the launch) is answered once it is.
    @Test func answersBeforeATargetAreHeldUntilOneIsSet() async throws {
        let mirror = try TerminalMirror(columns: 80, rows: 24, theme: .default)
        mirror.feed(Data("\(Self.esc)[5n".utf8), answering: true)
        await mirror.drained()
        let replies = Replies()
        mirror.setReplyTarget(replies.target)
        #expect(replies.text == "\(Self.esc)[0n")
        // A cleared target (the process exited) holds again, for the restarted process's first answers.
        mirror.setReplyTarget(nil)
        mirror.feed(Data("\(Self.esc)[c".utf8), answering: true)
        await mirror.drained()
        #expect(replies.text == "\(Self.esc)[0n")
        let next = Replies()
        mirror.setReplyTarget(next.target)
        #expect(next.text == "\(Self.esc)[?62;22c")
        #expect(replies.text == "\(Self.esc)[0n")
    }

    /// A blocking feed over the backlog limit waits for the parser, so a flood can't pile up in memory.
    @Test func aBlockingFeedPastTheLimitWaitsForTheBacklog() throws {
        let mirror = try TerminalMirror(columns: 80, rows: 24, theme: .default, maxPendingBytes: 4)
        mirror.feed(Data("hello world".utf8), answering: false, blocking: true)
        #expect(mirror.pendingBytes == 0)
    }

    @Test func defaultThemeIsDark() async throws {
        let (mirror, replies) = try Self.mirror()
        mirror.feed(Data("\(Self.esc)[?996n\(Self.esc)]11;?\u{07}".utf8), answering: true)
        await mirror.drained()
        #expect(replies.text == "\(Self.esc)[?997;1n\(Self.esc)]11;rgb:1e1e/1e1e/1e1e\u{07}")
    }

    @Test func themeSetsTheReportedColoursAndPushesTheSchemeTo2031() async throws {
        let (mirror, replies) = try Self.mirror()
        let sessionID = SessionID(host: HostID(rawValue: "test"))
        let light = TerminalMirrorTheme(TerminalThemeParams(sessionID: sessionID, scheme: .light, foreground: "#102030", background: "#FAFBFC"))
        // No 2031: no push.
        mirror.apply(light, answering: true)
        await mirror.drained()
        #expect(replies.text.isEmpty)
        mirror.feed(Data("\(Self.esc)]10;?\u{07}\(Self.esc)]11;?\u{07}\(Self.esc)]12;?\u{07}".utf8), answering: true)
        await mirror.drained()
        #expect(replies.text == "\(Self.esc)]10;rgb:1010/2020/3030\u{07}\(Self.esc)]11;rgb:fafa/fbfb/fcfc\u{07}\(Self.esc)]12;rgb:1010/2020/3030\u{07}")

        let (subscribed, pushes) = try Self.mirror()
        subscribed.feed(Data("\(Self.esc)[?2031h".utf8), answering: true)
        subscribed.apply(light, answering: false)
        await subscribed.drained()
        #expect(pushes.text.isEmpty, "a client is attached: it pushes, not the daemon")
        subscribed.apply(TerminalMirrorTheme.default, answering: true)
        await subscribed.drained()
        #expect(pushes.text == "\(Self.esc)[?997;1n")
    }

    @Test func missingColoursKeepTheDefaults() {
        let sessionID = SessionID(host: HostID(rawValue: "test"))
        let theme = TerminalMirrorTheme(TerminalThemeParams(sessionID: sessionID, scheme: .light, foreground: nil, background: "#FFFFFF"))
        #expect(theme.foreground == TerminalMirrorTheme.default.foreground)
        #expect(theme.background == TerminalMirrorColor(red: 0xFF, green: 0xFF, blue: 0xFF))
        #expect(theme.scheme == .light)
    }

    @Test func resizeChangesTheGrid() async throws {
        let (mirror, replies) = try Self.mirror(columns: 20, rows: 5)
        mirror.resize(columns: 30, rows: 8, answering: true)
        mirror.feed(Data("\(Self.esc)[99;99H\(Self.esc)[6n".utf8), answering: true)
        await mirror.drained()
        #expect(replies.text == "\(Self.esc)[8;30R")
    }

    /// A restored terminal's mirror rebuilt from its persisted bytes shows what the live one showed.
    @Test func persistedBytesRebuildTheSameScreen() async throws {
        let (live, _) = try Self.mirror(columns: 40, rows: 10)
        for stream in TerminalMirrorFixtures.streams { live.feed(Data(stream.utf8), answering: true) }
        let (restored, replies) = try Self.mirror(columns: 40, rows: 10)
        restored.feed(TerminalMirrorFixtures.bytes, answering: false)
        let liveScreen = await live.screen()
        #expect(liveScreen.contains("hello vim"))
        #expect(await restored.screen() == liveScreen)
        #expect(replies.text.isEmpty)
    }

    @Test func compressionRunsOncePerChange() async throws {
        let (mirror, _) = try Self.mirror()
        let lines = (0 ..< 10_000).map { "compressible line \($0 % 10) xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }.joined(separator: "\r\n")
        mirror.feed(Data(lines.utf8), answering: false)
        let before = await mirror.residentBytes()
        #expect(await mirror.compressIfChanged(), "quiet since the last look: compressed")
        #expect(await mirror.residentBytes() < before)
        #expect(await !mirror.compressIfChanged(), "nothing changed since: no work")
        mirror.feed(Data("more\r\n".utf8), answering: false)
        #expect(await mirror.compressIfChanged())
    }
}
