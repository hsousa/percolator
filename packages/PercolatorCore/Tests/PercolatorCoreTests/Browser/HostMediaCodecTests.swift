import Foundation
import Testing
@testable import PercolatorCore
import PercolatorProtocol

/// The daemon's host media codec (#317) against the host's `media_tests.cc` rows (byte for byte).
@Suite(.timeLimit(.minutes(1))) struct HostMediaCodecTests {
    private func record(_ sid: String = "m1", flags: UInt8 = 1, payload: Data = Data([0, 0, 0, 1, 0x65])) -> HostMediaRecord {
        HostMediaRecord(sid: sid, flags: flags, ptsUs: 0x0102, width: 640, height: 360, ltr: 5, crop: nil, payload: payload)
    }

    private static func be32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    /// flags 0, pts, w, h, ltr (host `TestRecordGarbage` `tail`).
    private static let tail = [UInt8](repeating: 0, count: 1 + 8 + 2 + 2 + 8)

    @Test func goldenMatchesTheHost() throws {
        // Same bytes as host media_tests.cc TestRecordGolden.
        let expected: [UInt8] = [0, 0, 0, 29, 2, 0x6D, 0x31, 1, 0, 0, 0, 0, 0, 0, 1, 2, 2, 0x80, 1, 0x68, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 1, 0x65]
        #expect(Array(HostMediaCodec.encode(record())) == expected)
        var buffer = Data(expected)
        #expect(try HostMediaCodec.take(&buffer) == [record()])
        #expect(buffer.isEmpty)
    }

    @Test func splitsPartialAndMultipleRecords() throws {
        var stream = HostMediaCodec.encode(record("a")) + HostMediaCodec.encode(record("b", flags: 2))
        var head = stream.prefix(10)
        #expect(try HostMediaCodec.take(&head).isEmpty)
        #expect(head.count == 10)
        let all = try HostMediaCodec.take(&stream)
        #expect(all.map(\.sid) == ["a", "b"] && all[1].isRefresh)
        #expect(stream.isEmpty)
    }

    @Test func aPartialTailIsKeptAfterWholeRecords() throws {
        let first = HostMediaCodec.encode(record("a"))
        let second = HostMediaCodec.encode(record("b"))
        var buffer = first + second.prefix(7)
        #expect(try HostMediaCodec.take(&buffer).map(\.sid) == ["a"])
        #expect(buffer == second.prefix(7))
        buffer += second.dropFirst(7)
        #expect(try HostMediaCodec.take(&buffer).map(\.sid) == ["b"])
        #expect(buffer.isEmpty)
    }

    @Test func aSlicedBufferWithANonZeroStartIndexDecodes() throws {
        let whole = Data([9, 9, 9]) + HostMediaCodec.encode(record("s")) + HostMediaCodec.encode(record("t"))
        var slice = whole.dropFirst(3)
        #expect(slice.startIndex == 3)
        #expect(try HostMediaCodec.take(&slice).map(\.sid) == ["s", "t"])
        #expect(slice.isEmpty)
    }

    @Test func nextTakesOneRecordAndKeepsTheRestUntilAHostileOne() throws {
        let good = record("a")
        var buffer = HostMediaCodec.encode(good) + HostMediaCodec.encode(record("b")) + Data([0xFF, 0xFF, 0xFF, 0xFF])
        #expect(try HostMediaCodec.next(&buffer) == good)
        #expect(try HostMediaCodec.next(&buffer)?.sid == "b")
        #expect(throws: HostMediaCodec.Failure.oversize) { try HostMediaCodec.next(&buffer) }
        var partial = HostMediaCodec.encode(good).prefix(12)
        #expect(try HostMediaCodec.next(&partial) == nil)
        #expect(partial.count == 12)
        var empty = Data()
        #expect(try HostMediaCodec.next(&empty) == nil)
    }

    @Test func hostileRecordsThrow() {
        var huge = Data([0x7F, 0xFF, 0xFF, 0xFF])
        #expect(throws: HostMediaCodec.Failure.oversize) { try HostMediaCodec.take(&huge) }
        var badSid = HostMediaCodec.encode(record("a"))
        badSid[5] = 0x20  // space: not a sid character
        #expect(throws: HostMediaCodec.Failure.malformed) { try HostMediaCodec.take(&badSid) }
        var zeroSid = Data([0, 0, 0, 22, 0] + [UInt8](repeating: 0, count: 21))
        #expect(throws: HostMediaCodec.Failure.malformed) { try HostMediaCodec.take(&zeroSid) }
        var cropShort = Data([0, 0, 0, 23, 1, 0x61, 8] + [UInt8](repeating: 0, count: 20))
        #expect(throws: HostMediaCodec.Failure.malformed) { try HostMediaCodec.take(&cropShort) }
    }

    /// The host's `TestRecordGarbage` rows that are whole records (len matches the bytes): every one malformed.
    private static var garbageRows: [(String, [UInt8])] {
        let tail = Self.tail
        let oneSid: [UInt8] = be32(UInt32(1 + 2 + tail.count))
        var rows: [(String, [UInt8])] = []
        rows.append(("len 0", be32(0)))
        rows.append(("sidLen 0", be32(UInt32(1 + tail.count)) + [0] + tail))
        let longSid: [UInt8] = [UInt8](repeating: 0x61, count: 33)
        rows.append(("sidLen 33", be32(UInt32(1 + 33 + tail.count)) + [0x21] + longSid + tail))
        rows.append(("sid with a slash", oneSid + [2, 0x61, 0x2F] + tail))
        rows.append(("sid with a NUL", oneSid + [2, 0x61, 0] + tail))
        rows.append(("sid with a high byte", oneSid + [2, 0xC3, 0xA9] + tail))
        rows.append(("sidLen past the end", be32(5) + [0x20, 0x61, 0x62, 0x63, 0x64]))
        rows.append(("header cut after sid", be32(1 + 2 + 5) + [2, 0x61, 0x62] + [UInt8](repeating: 0, count: 5)))
        let cropBody: [UInt8] = [2, 0x61, 0x62, 8] + [UInt8](repeating: 0, count: tail.count - 1 + 4)
        rows.append(("crop flag without crop", be32(UInt32(cropBody.count)) + cropBody))
        return rows
    }

    @Test func garbageRowsAreMalformed() {
        for (what, bytes) in Self.garbageRows {
            var buffer = Data(bytes)
            #expect(throws: HostMediaCodec.Failure.malformed, Comment(rawValue: what)) { try HostMediaCodec.take(&buffer) }
        }
    }

    @Test func lengthsPastTheBoundAreOversizeAsSoonAsTheLengthIsIn() throws {
        // Exactly the largest legal length waits for its body; one more is refused before any body byte.
        var largest = Data(Self.be32(UInt32(HostMediaCodec.maxRecord - 4)))
        #expect(try HostMediaCodec.take(&largest).isEmpty)
        #expect(largest.count == 4)
        var over = Data(Self.be32(UInt32(HostMediaCodec.maxRecord - 4 + 1)))
        #expect(throws: HostMediaCodec.Failure.oversize) { try HostMediaCodec.take(&over) }
        var max = Data(Self.be32(0xFFFF_FFFF) + [UInt8](repeating: 0x78, count: 64))
        #expect(throws: HostMediaCodec.Failure.oversize) { try HostMediaCodec.take(&max) }
        // Three length bytes: nothing to decide yet.
        var three = Data([0xFF, 0xFF, 0xFF])
        #expect(try HostMediaCodec.take(&three).isEmpty)
        #expect(three.count == 3)
        #expect(HostMediaCodec.maxRecord == 4 + 1 + 32 + 1 + 8 + 2 + 2 + 8 + 8 + 4 + SimulatorWire.maxStillBytes)
    }

    @Test func aPayloadOverTheLimitInsideTheBoundIsMalformed() {
        // No crop flag: 8 spare bytes under maxRecord, so a payload 1 over maxPayload still passes the length bound.
        let sid: [UInt8] = [0x61, 0x62]
        let body = [UInt8(sid.count)] + sid + Self.tail + [UInt8](repeating: 0x70, count: HostMediaCodec.maxPayload + 1)
        var buffer = Data(Self.be32(UInt32(body.count)) + body)
        #expect(throws: HostMediaCodec.Failure.malformed) { try HostMediaCodec.take(&buffer) }
    }

    @Test func everyPrefixOfACropRecordWaitsAndNeverDecodes() throws {
        let whole = HostMediaCodec.encode(HostMediaRecord(
            sid: "s_1-Z", flags: HostMediaRecord.crop | HostMediaRecord.keyframe, ptsUs: 1, width: 2, height: 3, ltr: 0,
            crop: LaneRegion(x: 1, y: 2, w: 3, h: 4), payload: Data("payload".utf8)))
        for count in 0 ..< whole.count {
            var prefix = whole.prefix(count)
            #expect(try HostMediaCodec.take(&prefix).isEmpty, "prefix \(count)")
            #expect(prefix.count == count)
        }
    }

    @Test func randomBytesNeverCrashAndOnlyDecodeValidSids() {
        var generator = SplitMix(seed: 317)
        for _ in 0 ..< 2000 {
            var junk = Data((0 ..< Int(generator.next() % 64)).map { _ in UInt8(truncatingIfNeeded: generator.next()) })
            if let records = try? HostMediaCodec.take(&junk) {
                for record in records { #expect(HostMediaCodec.isValidSid(record.sid)) }
            }
        }
    }

    @Test func limitsAreAcceptedAndCropRoundTrips() throws {
        let sid = String(repeating: "Z", count: 32)
        let biggest = HostMediaRecord(sid: sid, flags: HostMediaRecord.ended, ptsUs: .max, width: .max, height: .max, ltr: .max,
                                      crop: nil, payload: Data(repeating: 0x7F, count: HostMediaCodec.maxPayload))
        var bytes = HostMediaCodec.encode(biggest)
        #expect(bytes.count == 4 + 1 + 32 + 1 + 8 + 2 + 2 + 8 + HostMediaCodec.maxPayload)
        let back = try HostMediaCodec.take(&bytes)
        #expect(back == [biggest])
        #expect(back.first?.isEnded == true && back.first?.isKeyframe == false)

        let cropped = HostMediaRecord(sid: "c", flags: HostMediaRecord.crop | HostMediaRecord.hevc, ptsUs: 7, width: 8, height: 9,
                                      ltr: 0, crop: LaneRegion(x: 1, y: 2, w: 3, h: 0xFFFF), payload: Data("p".utf8))
        var croppedBytes = HostMediaCodec.encode(cropped)
        #expect(croppedBytes.count == 4 + 1 + 1 + 1 + 8 + 2 + 2 + 8 + 8 + 1)
        #expect(Array(croppedBytes.suffix(9)) == [0, 1, 0, 2, 0, 3, 0xFF, 0xFF, 0x70])
        #expect(try HostMediaCodec.take(&croppedBytes) == [cropped])
    }

    @Test func cropIsWrittenOnlyWithItsFlag() throws {
        // A crop value without the flag is not written (host: the crop fields of the input are ignored).
        let unflagged = HostMediaRecord(sid: "u", flags: 0, ptsUs: 0, width: 0, height: 0, ltr: 0,
                                        crop: LaneRegion(x: 9, y: 9, w: 9, h: 9), payload: Data())
        var bytes = HostMediaCodec.encode(unflagged)
        #expect(bytes.count == 4 + 1 + 1 + 1 + 8 + 2 + 2 + 8)
        #expect(try HostMediaCodec.take(&bytes).first?.crop == nil)
        // The flag without a value writes a zero region.
        var flagged = HostMediaCodec.encode(HostMediaRecord(sid: "f", flags: HostMediaRecord.crop, ptsUs: 0, width: 0, height: 0,
                                                            ltr: 0, crop: nil, payload: Data()))
        #expect(try HostMediaCodec.take(&flagged).first?.crop == LaneRegion(x: 0, y: 0, w: 0, h: 0))
    }

    @Test func flagAccessorsReadTheirBits() {
        let all = record(flags: 0xFF)
        #expect(all.isKeyframe && all.isRefresh && all.isEnded)
        let none = record(flags: 0)
        #expect(!none.isKeyframe && !none.isRefresh && !none.isEnded)
        #expect(record(flags: HostMediaRecord.hevc).isKeyframe == false)
        #expect([HostMediaRecord.keyframe, HostMediaRecord.refresh, HostMediaRecord.hevc, HostMediaRecord.crop, HostMediaRecord.ended]
            == [1, 2, 4, 8, 0x80])
    }

    /// #1521, host `TestStillRecords`: the content id after the crop, a still's own payload limit.
    @Test func contentAndStillRecords() throws {
        let still = HostMediaRecord(sid: "m1", flags: HostMediaRecord.content | HostMediaRecord.still, ptsUs: 1, width: 2, height: 3, ltr: 0,
                                    crop: nil, content: 0xDEAD_BEEF, payload: Data([7]))
        let expected: [UInt8] = [0, 0, 0, 29, 2, 0x6D, 0x31, 0x30, 0, 0, 0, 0, 0, 0, 0, 1, 0, 2, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0,
                                 0xDE, 0xAD, 0xBE, 0xEF, 7]
        #expect(Array(HostMediaCodec.encode(still)) == expected)
        var buffer = Data(expected)
        #expect(try HostMediaCodec.take(&buffer) == [still] && still.isStill && !still.isEnded)
        var both = HostMediaRecord(sid: "m1", flags: HostMediaRecord.crop | HostMediaRecord.content, ptsUs: 1, width: 2, height: 3, ltr: 0,
                                   crop: LaneRegion(x: 1, y: 2, w: 3, h: 4), content: 9, payload: Data([7]))
        buffer = HostMediaCodec.encode(both)
        #expect(try HostMediaCodec.take(&buffer) == [both])
        both.crop = nil
        both.payload = Data()
        // Its content id cut short.
        var short = Data(Self.be32(UInt32(1 + 2 + Self.tail.count + 3)) + [2, 0x61, 0x62, 0x10] + Self.tail.dropFirst() + [0, 0, 0])
        #expect(throws: HostMediaCodec.Failure.malformed) { try HostMediaCodec.take(&short) }

        var large = still
        large.payload = Data(count: HostMediaCodec.maxPayload + 1)
        buffer = HostMediaCodec.encode(large)
        #expect(try HostMediaCodec.take(&buffer).first?.payload.count == large.payload.count)
        large.flags = HostMediaRecord.content
        buffer = HostMediaCodec.encode(large)
        #expect(throws: HostMediaCodec.Failure.malformed) { try HostMediaCodec.take(&buffer) }
    }

    @Test func sidRulesMatchTheHost() {
        #expect(HostMediaCodec.isValidSid("a") && HostMediaCodec.isValidSid("A-z_09"))
        #expect(HostMediaCodec.isValidSid(String(repeating: "a", count: 32)))
        for bad in ["", "a.b", "é", "a b", "a\n", "a\"", "a/", String(repeating: "a", count: 33)] {
            #expect(!HostMediaCodec.isValidSid(bad), "\(bad)")
        }
    }

    // MARK: - Control lines

    @Test func controlLinesAreCanonical() {
        let line = String(decoding: HostMediaCodec.control(.encode(tab: "t1", sid: "m1", bitrate: 4_000_000, fps: 60, maxPixels: 2_073_600), id: 3), as: UTF8.self)
        #expect(line == #"{"args":{"bitrate":"4000000","fps":"60","maxPixels":"2073600","sid":"m1","tab":"t1"},"id":3,"op":"encode"}"# + "\n")
        let ltr = String(decoding: HostMediaCodec.control(.ltr(sid: "m1", tokens: [1, 7]), id: 4), as: UTF8.self)
        #expect(ltr.contains(#""tokens":"1,7""#))
        #expect(String(decoding: HostMediaCodec.control(.hold(sid: "m1", on: false), id: 5), as: UTF8.self).contains(#""on":"false""#))
    }

    @Test func everyControlHasTheHostsExactArgs() throws {
        let rows: [(HostMediaControl, String, [String: String])] = [
            (.encode(tab: "t", sid: "s", bitrate: 100_000, fps: 1, maxPixels: 4096), "encode",
             ["tab": "t", "sid": "s", "bitrate": "100000", "fps": "1", "maxPixels": "4096"]),
            (.encode(tab: "t", sid: "s", bitrate: 100_000, fps: 1, maxPixels: 4096, fullColour: true), "encode",
             ["tab": "t", "sid": "s", "bitrate": "100000", "fps": "1", "maxPixels": "4096", "codec": "hevc444"]),
            (.encode(tab: "t", sid: "s", bitrate: 100_000, fps: 1, maxPixels: 4096, stills: true), "encode",
             ["tab": "t", "sid": "s", "bitrate": "100000", "fps": "1", "maxPixels": "4096", "stills": "true"]),
            (.rate(sid: "s", bitrate: 2_000_000, fps: 30), "rate", ["sid": "s", "bitrate": "2000000", "fps": "30"]),
            (.keyframe(sid: "s"), "keyframe", ["sid": "s"]),
            (.refresh(sid: "s"), "refresh", ["sid": "s"]),
            (.stop(sid: "s"), "stop", ["sid": "s"]),
            (.ltr(sid: "s", tokens: [UInt64.max]), "ltr", ["sid": "s", "tokens": "18446744073709551615"]),
            (.hold(sid: "s", on: true), "hold", ["sid": "s", "on": "true"]),
        ]
        for (control, op, args) in rows {
            let line = HostMediaCodec.control(control, id: 9)
            #expect(line.last == 0x0A && line.dropLast().firstIndex(of: 0x0A) == nil)
            let request = try JSONDecoder().decode(BrowserHostRequest.self, from: line.dropLast())
            #expect(request.op == op && request.args == args && request.id == 9 && request.tab == nil)
            #expect(control.isValid)
        }
    }

    @Test func hostileSidsStayOnOneLineAndAreInvalid() throws {
        for hostile in ["a\nb", "a\"}", "a\\", "\u{2028}", "a\u{0}b", String(repeating: "x", count: 33), ""] {
            let line = HostMediaCodec.control(.keyframe(sid: hostile), id: 1)
            #expect(line.last == 0x0A && line.dropLast().firstIndex(of: 0x0A) == nil, "\(hostile.debugDescription)")
            let request = try JSONDecoder().decode(BrowserHostRequest.self, from: line.dropLast())
            #expect(request.args["sid"] == hostile)
            #expect(!HostMediaControl.keyframe(sid: hostile).isValid)
            #expect(!HostMediaControl.encode(tab: "t", sid: hostile, bitrate: 1, fps: 1, maxPixels: 1).isValid)
        }
        // A hostile tab id is escaped as well.
        let encode = HostMediaControl.encode(tab: "t\n\"x", sid: "ok", bitrate: 1, fps: 1, maxPixels: 1)
        let line = HostMediaCodec.control(encode, id: 1)
        #expect(line.dropLast().firstIndex(of: 0x0A) == nil)
        #expect(try JSONDecoder().decode(BrowserHostRequest.self, from: line.dropLast()).args["tab"] == "t\n\"x")
    }

    @Test func controlValidityFollowsTheHostsStructuralRules() {
        #expect(!HostMediaControl.encode(tab: "", sid: "s", bitrate: 1, fps: 1, maxPixels: 1).isValid)
        #expect(!HostMediaControl.encode(tab: "t", sid: "s", bitrate: 0, fps: 1, maxPixels: 1).isValid)
        #expect(!HostMediaControl.encode(tab: "t", sid: "s", bitrate: 1, fps: -1, maxPixels: 1).isValid)
        #expect(!HostMediaControl.encode(tab: "t", sid: "s", bitrate: 1, fps: 1, maxPixels: 0).isValid)
        // Host ranges, both edges (a value outside would be dropped silently by the host).
        func encode(_ bitrate: Int, _ fps: Int, _ pixels: Int) -> Bool {
            HostMediaControl.encode(tab: "t", sid: "s", bitrate: bitrate, fps: fps, maxPixels: pixels).isValid
        }
        #expect(encode(100_000, 1, 4096) && encode(100_000_000, 60, 4096 * 2304))
        #expect(!encode(99_999, 30, 8192) && !encode(100_000_001, 30, 8192))
        #expect(!encode(1_000_000, 0, 8192) && !encode(1_000_000, 61, 8192))
        #expect(!encode(1_000_000, 30, 4095) && !encode(1_000_000, 30, 4096 * 2304 + 1))
        #expect(HostMediaControl.rate(sid: "s", bitrate: 100_000, fps: 60).isValid)
        #expect(HostMediaControl.rate(sid: "s", bitrate: 100_000_000, fps: 1).isValid)
        #expect(!HostMediaControl.rate(sid: "s", bitrate: 99_999, fps: 30).isValid)
        #expect(!HostMediaControl.rate(sid: "s", bitrate: 100_000_001, fps: 30).isValid)
        #expect(!HostMediaControl.rate(sid: "s", bitrate: 1_000_000, fps: 61).isValid)
        #expect(!HostMediaControl.rate(sid: "s", bitrate: 1, fps: 0).isValid)
        #expect(!HostMediaControl.ltr(sid: "s", tokens: []).isValid)
        #expect(!HostMediaControl.ltr(sid: "s", tokens: [0]).isValid)
        #expect(!HostMediaControl.ltr(sid: "s", tokens: Array(repeating: 1, count: 65)).isValid)
        #expect(HostMediaControl.ltr(sid: "s", tokens: Array(repeating: 1, count: 64)).isValid)
        #expect(HostMediaControl.hold(sid: "s", on: false).isValid && HostMediaControl.stop(sid: "s").isValid)
    }

    // MARK: - Parameter sets

    private static func nal(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
        be32(UInt32(body.count + 1)) + [type] + body
    }

    @Test func parameterSetsAreSplitOff() throws {
        let avcc = Data(Self.nal(0x67, [1, 2]) + Self.nal(0x68, [3]) + Self.nal(0x65, [9, 9]))
        let split = try #require(HostMediaCodec.splitParameterSets(avcc))
        #expect(split.sets == [Data([0x67, 1, 2]), Data([0x68, 3])])
        #expect(split.rest == Data(Self.nal(0x65, [9, 9])))
        #expect(HostMediaCodec.splitParameterSets(Data([0, 0, 0, 9, 0x65])) == nil)  // length past the end
    }

    @Test func parameterSetSplitEdges() throws {
        // No sets: everything is rest; empty input splits into nothing.
        let plain = Data(Self.nal(0x41, [3, 3]))
        #expect(try #require(HostMediaCodec.splitParameterSets(plain)).sets.isEmpty)
        #expect(try #require(HostMediaCodec.splitParameterSets(plain)).rest == plain)
        let empty = try #require(HostMediaCodec.splitParameterSets(Data()))
        #expect(empty.sets.isEmpty && empty.rest.isEmpty)
        // The type is the low five bits (nal_ref_idc ignored); sets after a slice are still taken; order kept.
        let mixed = Data(Self.nal(0x65, [1]) + Self.nal(0x07, [2]) + Self.nal(0x06, [5]) + Self.nal(0x28, [3]))
        let split = try #require(HostMediaCodec.splitParameterSets(mixed))
        #expect(split.sets == [Data([0x07, 2]), Data([0x28, 3])])
        #expect(split.rest == Data(Self.nal(0x65, [1]) + Self.nal(0x06, [5])))
        // A sliced input (non-zero start index).
        let sliced = (Data([1, 2]) + Data(Self.nal(0x67, [4]))).dropFirst(2)
        #expect(try #require(HostMediaCodec.splitParameterSets(sliced)).sets == [Data([0x67, 4])])
        // HEVC (#1528): VPS 32, SPS 33, PPS 34 (type in bits 1-6); a SEI (39) and the picture (IDR 19) stay.
        let hevc = Data(Self.nal(32 << 1, [1]) + Self.nal(33 << 1, [2]) + Self.nal(34 << 1, [3]) + Self.nal(39 << 1, [4]) + Self.nal(19 << 1, [5]))
        let full = try #require(HostMediaCodec.splitParameterSets(hevc, hevc: true))
        #expect(full.sets == [Data([64, 1]), Data([66, 2]), Data([68, 3])])
        #expect(full.rest == Data(Self.nal(39 << 1, [4]) + Self.nal(19 << 1, [5])))
        // Malformed: a zero-length unit, a truncated length, a huge length.
        #expect(HostMediaCodec.splitParameterSets(Data([0, 0, 0, 0])) == nil)
        #expect(HostMediaCodec.splitParameterSets(Data(Self.nal(0x65, [1]) + [0, 0])) == nil)
        #expect(HostMediaCodec.splitParameterSets(Data([0xFF, 0xFF, 0xFF, 0xFF, 0x67])) == nil)
    }
}

/// The scriptable host media later tasks drive (#317).
@Suite(.timeLimit(.minutes(1))) struct FakeHostMediaTests {
    @Test func framesAreWellFormedAndCloseEndsEverything() async throws {
        let media = FakeHostMedia()
        media.emit("m1", keyframe: true, ltr: 3, bytes: 100)
        media.emit("m1", refresh: true, bytes: 50)
        media.end("m1", reason: "tabClosed")
        var iterator = media.records.makeAsyncIterator()
        let key = try #require(await iterator.next())
        #expect(key.isKeyframe && key.ltr == 3 && key.payload.count >= 100)  // sizes are approximate
        #expect(try #require(HostMediaCodec.splitParameterSets(key.payload)).sets.count == 2)
        let delta = try #require(await iterator.next())
        #expect(delta.isRefresh && !delta.isKeyframe && delta.payload.count == 50)
        #expect(try #require(HostMediaCodec.splitParameterSets(delta.payload)).sets.isEmpty)
        let ended = try #require(await iterator.next())
        #expect(ended.isEnded && ended.payload == Data("tabClosed".utf8))
        try await media.send(.keyframe(sid: "m1"))
        #expect(media.sent == [.keyframe(sid: "m1")])
        await media.close()
        #expect(await iterator.next() == nil && media.isClosed)
        await #expect(throws: BrowserHostError.unavailable("media closed")) { try await media.send(.stop(sid: "m1")) }
    }
}

/// Deterministic generator for the garbage rows.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
