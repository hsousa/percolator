import Foundation
import Testing

@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1)))
struct PublicSuffixTests {
    @Test func hostRows() {
        let rows: [(String, String?)] = [
            ("www.example.com", "example.com"),
            ("a.b.example.co.uk", "example.co.uk"),
            ("example.co.uk", "example.co.uk"),
            ("user.github.io", "user.github.io"),
            ("x.user.github.io", "user.github.io"),
            ("localhost", "localhost"),
            ("127.0.0.1", "127.0.0.1"),
            ("[::1]", "::1"),
            ("::1", "::1"),
            ("[2001:DB8::1]", "2001:db8::1"),
            ("EXAMPLE.COM.", "example.com"),
            ("WWW.Example.COM", "example.com"),
            ("co.uk", "co.uk"),
            ("github.io", "github.io"),
            ("", nil),
            (".", nil),
            ("xn--e1afmkfd.xn--p1ai", "xn--e1afmkfd.xn--p1ai"),
            ("www.xn--e1afmkfd.xn--p1ai", "xn--e1afmkfd.xn--p1ai"),
            ("exa mple.com", nil),
            ("exam\0ple.com", nil),
            ("a..com", nil),
            (".example.com", nil),
            ("999.1.1.1", nil),
            ("192.168.1", nil),
            ("10.168.1", nil),
            ("0x7f.1", nil),
            ("a.0X7f", nil),
            ("1.2.3.4.5", nil),
            ("127.1", nil),
            ("2130706433", nil),
            ("[g::1]", nil),
            ("a。com", nil),
            ("bücher.de", nil),
            ("a%40b.com", nil),
            ("a@b.com", nil),
            ("a|b.com", nil),
        ]
        for (host, expected) in rows {
            #expect(PublicSuffix.site(forHost: host) == expected, "host \(host.debugDescription)")
        }
    }

    @Test func overlongHostIsNil() {
        let label = String(repeating: "a", count: 60)
        let long = [label, label, label, label, label, "com"].joined(separator: ".")
        #expect(long.utf8.count > 253)
        #expect(PublicSuffix.site(forHost: long) == nil)
    }

    @Test func urlRows() {
        let rows: [(String, String?)] = [
            ("http://login.example.com:8080/x", "example.com"),
            ("HTTPS://Login.Example.COM/", "example.com"),
            ("https://evil.com@good.com/", "good.com"),
            ("https://user:pw@sub.good.co.uk:444/p?q=1#f", "good.co.uk"),
            ("http://[::1]:3000/", "::1"),
            ("http://127.0.0.1:8080", "127.0.0.1"),
            ("http://localhost:3000", "localhost"),
            ("https://good.com\\@evil.com/", nil),
            ("https://evil.com\\@good.com/", nil),
            ("https://evil.com%40good.com/", nil),
            ("https://good.com\t@evil.com/", nil),
            ("https://good.com\n@evil.com/", nil),
            ("https://good .com/", nil),
            ("https://a。com/", nil),
            ("http://[g::1]/", nil),
            ("ftp://x.com", nil),
            ("javascript:alert(1)", nil),
            ("file:///etc/passwd", nil),
            ("about:blank", nil),
            ("example.com", nil),
            ("", nil),
        ]
        for (url, expected) in rows {
            #expect(PublicSuffix.site(forURL: url) == expected, "url \(url.debugDescription)")
        }
    }

    @Test func realListRows() {
        let rows: [(String, String)] = [
            // ICANN multi-label suffixes the old hand list lacked.
            ("bank.co.il", "bank.co.il"), ("a.bank.co.il", "bank.co.il"), ("co.il", "co.il"),
            ("x.com.sg", "x.com.sg"), ("a.x.com.sg", "x.com.sg"),
            // PRIVATE section: tunnels and hosting platforms.
            ("evil.ngrok-free.app", "evil.ngrok-free.app"), ("a.evil.ngrok-free.app", "evil.ngrok-free.app"),
            ("x.fly.dev", "x.fly.dev"), ("a.x.fly.dev", "x.fly.dev"),
            ("x.onrender.com", "x.onrender.com"), ("a.x.onrender.com", "x.onrender.com"),
            // `s3.us-west-2.amazonaws.com` is an exact PRIVATE rule (the list has no `amazonaws.com` rule), so a
            // bucket host is its own site and a deeper host collapses to bucket-level.
            ("bucket.s3.us-west-2.amazonaws.com", "bucket.s3.us-west-2.amazonaws.com"),
            ("a.b.s3.us-west-2.amazonaws.com", "b.s3.us-west-2.amazonaws.com"),
            ("s3.us-west-2.amazonaws.com", "s3.us-west-2.amazonaws.com"),
            // `*.compute.amazonaws.com`.
            ("ec2-1.us-east-1.compute.amazonaws.com", "ec2-1.us-east-1.compute.amazonaws.com"),
            ("a.ec2-1.us-east-1.compute.amazonaws.com", "ec2-1.us-east-1.compute.amazonaws.com"),
            // Default rule `*` for an unknown TLD.
            ("foo.bar.zzzz", "bar.zzzz"), ("bar.zzzz", "bar.zzzz"), ("zzzz", "zzzz"),
            // Bare suffixes are returned as they are.
            ("com", "com"), ("co.uk", "co.uk"), ("uk.com", "uk.com"),
            ("example.uk.com", "example.uk.com"), ("b.example.uk.com", "example.uk.com"),
            ("a.b.example.com", "example.com"), ("test.ac", "test.ac"), ("www.test.ac", "test.ac"),
            // Wildcard `*.ck` with exception `!www.ck`.
            ("ck", "ck"), ("foo.ck", "foo.ck"), ("a.foo.ck", "a.foo.ck"), ("b.a.foo.ck", "a.foo.ck"),
            ("www.ck", "www.ck"), ("www.www.ck", "www.ck"),
            // Wildcard `*.mm`.
            ("mm", "mm"), ("c.mm", "c.mm"), ("b.c.mm", "b.c.mm"), ("a.b.c.mm", "b.c.mm"),
            // Wildcard `*.kobe.jp` with exception `!city.kobe.jp`.
            ("kobe.jp", "kobe.jp"), ("c.kobe.jp", "c.kobe.jp"), ("b.c.kobe.jp", "b.c.kobe.jp"),
            ("a.b.c.kobe.jp", "b.c.kobe.jp"), ("city.kobe.jp", "city.kobe.jp"), ("www.city.kobe.jp", "city.kobe.jp"),
            ("test.jp", "test.jp"), ("www.test.jp", "test.jp"), ("ac.jp", "ac.jp"), ("www.test.ac.jp", "test.ac.jp"),
            // Punycode TLD rule (`中国`) and a subdomain rule under cn.
            ("xn--fiqs8s", "xn--fiqs8s"), ("a.xn--fiqs8s", "a.xn--fiqs8s"),
            ("www.a.xn--fiqs8s", "a.xn--fiqs8s"), ("example.xn--55qx5d.cn", "example.xn--55qx5d.cn"),
            ("test.k12.ak.us", "test.k12.ak.us"), ("www.test.k12.ak.us", "test.k12.ak.us"),
        ]
        for (host, expected) in rows {
            #expect(PublicSuffix.site(forHost: host) == expected, "host \(host)")
        }
    }

    @Test func generatedDataIsPlausibleAndWellFormed() {
        #expect(PublicSuffix.exactRules.count > 5000)
        #expect(PublicSuffix.exactRules.count == PublicSuffixData.exactCount)
        #expect(PublicSuffix.wildcardRules.count == PublicSuffixData.wildcardCount)
        #expect(PublicSuffix.exceptionRules.count == PublicSuffixData.exceptionCount)
        #expect(PublicSuffixData.exceptionCount > 0 && PublicSuffixData.wildcardCount > 100)
        #expect(PublicSuffixData.sha256.count == 64)
        for rules in [PublicSuffix.exactRules, PublicSuffix.wildcardRules, PublicSuffix.exceptionRules] {
            for rule in rules {
                #expect(!rule.isEmpty && rule == rule.lowercased(), "rule \(rule)")
                #expect(!rule.contains("*") && !rule.contains("!") && !rule.hasPrefix(".") && !rule.hasSuffix("."), "rule \(rule)")
                #expect(rule.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7f }, "rule \(rule)")
            }
        }
        #expect(PublicSuffix.exactRules.contains("co.uk") && PublicSuffix.exactRules.contains("github.io"))
        #expect(PublicSuffix.wildcardRules.contains("ck") && PublicSuffix.exceptionRules.contains("www.ck"))
    }

    @Test func generatedFileHeaderIsPresent() throws {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PercolatorCore/Browser/PublicSuffixData.swift").path
        let head = try String(contentsOfFile: path, encoding: .utf8).prefix(1200)
        #expect(head.contains("GENERATED by scripts/gen-public-suffix.py. DO NOT EDIT."))
        #expect(head.contains("https://publicsuffix.org/list/public_suffix_list.dat"))
        #expect(head.contains("Retrieved:") && head.contains("SHA-256: \(PublicSuffixData.sha256)"))
    }
}
