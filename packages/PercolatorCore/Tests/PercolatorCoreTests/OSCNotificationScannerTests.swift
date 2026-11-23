import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

private func bytes(_ text: String) -> Data { Data(text.utf8) }

private func scan(_ chunks: [Data]) -> [TerminalAlert] {
    let scanner = OSCNotificationScanner()
    return chunks.flatMap { scanner.feed($0) }
}

private func scan(_ text: String) -> [TerminalAlert] { scan([bytes(text)]) }

@Suite(.timeLimit(.minutes(1))) struct OSCNotificationScannerTests {
    @Test func osc9WithBELAndWithSTTerminators() {
        #expect(scan("before\u{1B}]9;Build done\u{07}after") == [TerminalAlert(title: nil, body: "Build done")])
        #expect(scan("\u{1B}]9;Tests passed\u{1B}\\") == [TerminalAlert(title: nil, body: "Tests passed")])
    }

    @Test func the0x9CStringTerminatorDoesNotEndAnOSC() {
        let data = bytes("\u{1B}]9;no") + Data([0x9C]) + bytes("more\u{07}")
        // 0x9C is just a payload byte (invalid UTF-8 alone, decoded as U+FFFD); BEL ends it.
        #expect(scan([data]).count == 1)
        #expect(scan([data]).first?.body.hasPrefix("no") == true)
    }

    @Test func osc777NotifyCarriesTitleAndBodyAndTheBodyKeepsSemicolons() {
        #expect(scan("\u{1B}]777;notify;Deploy;step 1; step 2;done\u{07}") == [TerminalAlert(title: "Deploy", body: "step 1; step 2;done")])
        #expect(scan("\u{1B}]777;notify;Only title\u{07}") == [TerminalAlert(title: "Only title", body: "")])
        #expect(scan("\u{1B}]9;a;b\u{07}") == [TerminalAlert(title: nil, body: "a;b")])
    }

    @Test func osc777OtherVerbsAndOtherOSCsAreIgnored() {
        #expect(scan("\u{1B}]777;preexec;x;y\u{07}").isEmpty)
        #expect(scan("\u{1B}]777;notify\u{07}").isEmpty)
        #expect(scan("\u{1B}]0;window title\u{07}\u{1B}]8;;https://x\u{1B}\\link\u{1B}]8;;\u{1B}\\").isEmpty)
        #expect(scan("\u{1B}]99;x\u{07}\u{1B}]9\u{07}").isEmpty)
        #expect(scan("\u{1B}[31mred\u{1B}[0m\u{1B}(B\u{1B}7\u{1B}8 plain").isEmpty)
    }

    @Test func conEmuSubcommandFormsOfOSC9AreIgnored() {
        #expect(scan("\u{1B}]9;4;1;50\u{07}").isEmpty)
        #expect(scan("\u{1B}]9;12;\u{07}").isEmpty)
        // Digits not followed by `;` are a message.
        #expect(scan("\u{1B}]9;42 tests passed\u{07}") == [TerminalAlert(title: nil, body: "42 tests passed")])
    }

    @Test func aSequenceSplitAtEveryByteOffsetIsFoundOnce() {
        let stream = bytes("x\u{1B}[1mbold\u{1B}]777;notify;Title;Body; more\u{1B}\\tail\u{1B}]9;second\u{07}")
        let expected = [TerminalAlert(title: "Title", body: "Body; more"), TerminalAlert(title: nil, body: "second")]
        for cut in 0 ... stream.count {
            #expect(scan([stream.prefix(cut), stream.dropFirst(cut)]) == expected, "cut at \(cut)")
        }
        // And one byte at a time.
        #expect(scan(stream.map { Data([$0]) }) == expected)
    }

    @Test func anOversizedPayloadIsDroppedWholeAndScanningRecovers() {
        let huge = String(repeating: "a", count: OSCNotificationScanner.maxPayloadBytes + 10)
        #expect(scan("\u{1B}]9;\(huge)\u{07}").isEmpty)
        #expect(scan("\u{1B}]9;\(huge)\u{07}plain\u{1B}]9;after\u{07}") == [TerminalAlert(title: nil, body: "after")])
        // Split across chunks too.
        let stream = bytes("\u{1B}]9;\(huge)\u{1B}\\\u{1B}]9;after\u{07}")
        #expect(scan([stream.prefix(2000), stream.dropFirst(2000).prefix(3000), stream.dropFirst(5000)]) == [TerminalAlert(title: nil, body: "after")])
    }

    @Test func anUnterminatedSequenceSwallowsNothingAfterTheNextEscape() {
        // Never terminated: no alert, however much normal output follows.
        #expect(scan("\u{1B}]9;never ends\r\nnormal output\r\n$ ").isEmpty)
        // Interrupted by another sequence: dropped, and the next OSC is read normally.
        #expect(scan("\u{1B}]9;lost\r\n\u{1B}[0m$ \u{1B}]9;kept\u{07}") == [TerminalAlert(title: nil, body: "kept")])
        #expect(scan("\u{1B}]9;lost\u{1B}]9;kept\u{07}") == [TerminalAlert(title: nil, body: "kept")])
    }

    @Test func resetForgetsAPartialSequence() {
        let scanner = OSCNotificationScanner()
        #expect(scanner.feed(bytes("\u{1B}]9;partial")).isEmpty)
        scanner.reset()
        #expect(scanner.feed(bytes(" text\u{07}")).isEmpty)
        #expect(scanner.feed(bytes("\u{1B}]9;fresh\u{07}")) == [TerminalAlert(title: nil, body: "fresh")])
    }

    @Test func payloadMatchingIsByteLevelSoCombiningMarksDontMergeWithSemicolons() {
        #expect(scan("\u{1B}]9;\u{0301}x\u{07}") == [TerminalAlert(title: nil, body: "\u{0301}x")])
        #expect(scan("\u{1B}]777;notify;t\u{0301};b\u{07}") == [TerminalAlert(title: "t\u{0301}", body: "b")])
        #expect(scan("\u{1B}]777;\u{0301}notify;t;b\u{07}").isEmpty)
        // A combining mark right after `9;4` still leaves a subcommand a subcommand.
        #expect(scan("\u{1B}]9;4;\u{0301}x\u{07}").isEmpty)
    }

    @Test func everyFormatScalarClassIsStripped() {
        let stripped = ["\u{00AD}", "\u{180E}", "\u{E0001}", "\u{E0041}", "\u{E007F}", "\u{2063}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}", "\u{0600}", "\u{200E}", "\u{202E}"]
        for scalar in stripped {
            #expect(scan("\u{1B}]9;a\(scalar)b\u{07}") == [TerminalAlert(title: nil, body: "ab")], "U+\(scalar.unicodeScalars.first!.value)")
        }
        #expect(scan("\u{1B}]9;\u{00AD}\u{E0041}\u{07}").isEmpty)
    }

    @Test func aPayloadOfExactlyTheMaximumIsKeptAndOneByteMoreIsDropped() {
        let max = OSCNotificationScanner.maxPayloadBytes
        let kept = "9;" + String(repeating: "a", count: max - 2)
        #expect(kept.utf8.count == max)
        #expect(scan("\u{1B}]\(kept)\u{07}").count == 1)
        #expect(scan("\u{1B}]\(kept)a\u{07}").isEmpty)
        #expect(scan("\u{1B}]\(kept)a\u{07}\u{1B}]9;after\u{07}") == [TerminalAlert(title: nil, body: "after")])
    }

    @Test func embeddedControlsAndBidiAreStrippedAndEmptyResultsDropped() {
        let sneaky = "\u{1B}]777;notify;Pay\u{202E}moc.evil\u{202C};a\u{0001}b\u{007F}c\u{200B}d\u{FEFF}\u{2066}e\u{061C}\u{200F}\u{07}"
        #expect(scan(sneaky) == [TerminalAlert(title: "Paymoc.evil", body: "abcde")])
        #expect(scan("\u{1B}]9;\u{202E}\u{200B} \u{0002}\u{07}").isEmpty)
        #expect(scan("\u{1B}]777;notify;\u{200E};\u{FEFF}\u{07}").isEmpty)
        // C1 (as UTF-8) goes too.
        #expect(scan("\u{1B}]9;x\u{0085}y\u{009B}z\u{07}") == [TerminalAlert(title: nil, body: "xyz")])
    }

    /// #843: invalid UTF-8 from a program decodes lossily, stays bounded, and the wire notification still round-trips.
    @Test func invalidUTF8TitleAndBodyDecodeLossilyAndStillEncodeOnTheWire() throws {
        let junk = Data([0xFF, 0xFE, 0xC0, 0x80, 0xED, 0xA0, 0x80, 0xF8])
        var data = Data()
        data.append(bytes("\u{1B}]777;notify;T"))
        data.append(junk)
        data.append(bytes(";B"))
        data.append(junk)
        data.append(Data(repeating: 0xFF, count: 1000))
        data.append(bytes("\u{07}"))
        let alert = try #require(scan([data]).first)
        let title = try #require(alert.title)
        #expect(title.hasPrefix("T") && title.contains("\u{FFFD}"))
        #expect(title.count <= TerminalNotificationSanitizer.maxTitle)
        #expect(alert.body.hasPrefix("B") && alert.body.contains("\u{FFFD}"))
        #expect(alert.body.count <= TerminalNotificationSanitizer.maxBody)

        let host = HostID(rawValue: "t")
        let notification = HostNotification(
            id: "n", sessionID: SessionID(host: host, local: "s"), kind: .terminal,
            terminalID: TerminalID(host: host), title: alert.title, body: alert.body
        )
        let encoded = try PercolatorJSON.encoder().encode(notification)
        #expect(try PercolatorJSON.decoder().decode(HostNotification.self, from: encoded) == notification)
        #expect(String(data: encoded, encoding: .utf8) != nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct TerminalNotificationSanitizerTests {
    @Test func whitespaceCollapsesAndLineBreaksBecomeSpaces() {
        #expect(TerminalNotificationSanitizer.sanitize("  a\t\tb\r\n\nc   d  ", limit: 80) == "a b c d")
    }

    @Test func titleAndBodyAreCappedInCharacters() {
        let long = String(repeating: "é", count: 500)
        let alert = TerminalNotificationSanitizer.alert(title: long, body: long)
        #expect(alert?.title?.count == TerminalNotificationSanitizer.maxTitle)
        #expect(alert?.body.count == TerminalNotificationSanitizer.maxBody)
        let words = String(repeating: "ab ", count: 200)
        #expect(TerminalNotificationSanitizer.alert(title: nil, body: words)?.body.last != " ")
    }

    @Test func defaultIgnorableAndBlankFillersAreStripped() {
        // Hangul fillers, braille blank, CGJ, Hangul jungseong filler: invisible, so they can't hold an "empty" title.
        for scalar in ["\u{3164}", "\u{FFA0}", "\u{115F}", "\u{1160}", "\u{2800}", "\u{034F}"] {
            #expect(TerminalNotificationSanitizer.alert(title: scalar, body: "") == nil, "U+\(scalar.unicodeScalars.first!.value)")
            #expect(TerminalNotificationSanitizer.sanitize("a\(scalar)b", limit: 80) == "ab")
        }
        #expect(TerminalNotificationSanitizer.alert(title: "\u{3164}\u{3164}", body: "b") == TerminalAlert(title: nil, body: "b"))
        // Variation selectors stay: emoji presentation.
        #expect(TerminalNotificationSanitizer.sanitize("\u{2764}\u{FE0F}", limit: 80) == "\u{2764}\u{FE0F}")
    }

    @Test func aCombiningMarkFloodStaysWithinTheScalarCap() {
        let zalgo = "a" + String(repeating: "\u{0301}", count: 3000)
        #expect(zalgo.count == 1)
        let alert = TerminalNotificationSanitizer.alert(title: zalgo, body: zalgo)
        #expect(alert?.title?.unicodeScalars.count == TerminalNotificationSanitizer.maxTitle)
        #expect(alert?.body.unicodeScalars.count == TerminalNotificationSanitizer.maxBody)
        // Many marked characters: the Character cap or the scalar cap, whichever hits first.
        let many = String(repeating: "e\u{0301}\u{0302}", count: 500)
        let capped = TerminalNotificationSanitizer.sanitize(many, limit: 80)
        #expect(capped.unicodeScalars.count <= 80)
        #expect(capped.count <= 80)
        // Plain text under both caps is untouched.
        #expect(TerminalNotificationSanitizer.sanitize("héllo", limit: 80) == "héllo")
    }

    @Test func bothEmptyIsNoAlert() {
        #expect(TerminalNotificationSanitizer.alert(title: " ", body: "\u{0007}") == nil)
        #expect(TerminalNotificationSanitizer.alert(title: "t", body: "") == TerminalAlert(title: "t", body: ""))
        #expect(TerminalNotificationSanitizer.alert(title: "", body: "b") == TerminalAlert(title: nil, body: "b"))
    }
}

private final class TestInstant: Sendable {
    let value = Mutex(ContinuousClock.now)
    func advance(_ by: Duration) { value.withLock { $0 += by } }
    var now: @Sendable () -> ContinuousClock.Instant { { [self] in value.withLock { $0 } } }
}

private final class RoutedAlerts: Sendable {
    let items = Mutex<[String]>([])
}

@Suite(.timeLimit(.minutes(1))) struct TerminalAlertRateLimiterTests {
    static let host = HostID(rawValue: "t")

    @Test func oneAlertPerFiveSecondsPerTerminal() {
        let clock = TestInstant()
        let limiter = TerminalAlertRateLimiter(now: clock.now)
        let a = TerminalID(host: Self.host), b = TerminalID(host: Self.host)
        #expect(limiter.allow(a))
        #expect(!limiter.allow(a))
        // Another terminal has its own window.
        #expect(limiter.allow(b))
        clock.advance(.milliseconds(4999))
        #expect(!limiter.allow(a))
        clock.advance(.milliseconds(1))
        #expect(limiter.allow(a))
        #expect(!limiter.allow(a))
        #expect(limiter.allow(b))
    }

    @Test func forgettingATerminalStartsItFresh() {
        let clock = TestInstant()
        let limiter = TerminalAlertRateLimiter(now: clock.now)
        let a = TerminalID(host: Self.host)
        #expect(limiter.allow(a))
        limiter.forget(a)
        #expect(limiter.allow(a))
    }

    @Test func theRouterDropsExcessAndCallsTheHandlerWithSanitizedText() {
        let clock = TestInstant()
        let router = TerminalAlertRouter(limiter: TerminalAlertRateLimiter(now: clock.now))
        let got = RoutedAlerts()
        let session = SessionID(host: Self.host, local: "s")
        let terminal = TerminalID(host: Self.host)
        // No handler: nothing happens and no window is used up.
        router.route([TerminalAlert(title: nil, body: "early")], session: session, terminal: terminal)
        router.setHandler { s, t, title, body in
            #expect(s == session && t == terminal)
            got.items.withLock { $0.append("\(title ?? "-")|\(body)") }
        }
        router.route([TerminalAlert(title: "T", body: "one"), TerminalAlert(title: nil, body: "two")], session: session, terminal: terminal)
        clock.advance(.seconds(5))
        router.route([TerminalAlert(title: nil, body: "three")], session: session, terminal: terminal)
        #expect(got.items.withLock { $0 } == ["T|one", "-|three"])
    }
}
