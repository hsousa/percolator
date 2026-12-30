import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct BrowserMediaWireTests {
    let tab = BrowserTabID(host: HostID(rawValue: "mac"), local: "t1")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func attachDetachRequestsRoundTrip() throws {
        let attach = Request.browserMediaAttach(BrowserMediaAttachParams(tabID: tab, maxPixels: 1920 * 1080, maxFps: 60, codecs: [.h264]))
        #expect(attach.method == "browser.media.attach")
        let detach = Request.browserMediaDetach(BrowserMediaDetachParams(tabID: tab))
        #expect(detach.method == "browser.media.detach")
        for request in [attach, detach] {
            let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
        }
    }

    /// v90 (#418): a detach names the surface whose stream goes; nil (the page) stays byte-identical to older payloads, an
    /// unknown surface fails (never detaches the page instead).
    @Test func detachCarriesTheSurface() throws {
        #expect(try json(BrowserMediaDetachParams(tabID: tab)) == #"{"tabID":"mac:t1"}"#)
        let inspector = BrowserMediaDetachParams(tabID: tab, surface: .inspector)
        #expect(try json(inspector) == #"{"surface":"inspector","tabID":"mac:t1"}"#)
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaDetachParams.self, from: Data(json(inspector).utf8)) == inspector)
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaDetachParams.self, from: Data(#"{"tabID":"mac:t1"}"#.utf8)).surface == nil)
        #expect(throws: DecodingError.self) {
            try PercolatorJSON.decoder().decode(BrowserMediaDetachParams.self, from: Data(#"{"surface":"console","tabID":"mac:t1"}"#.utf8))
        }
    }

    /// v219 (#1521): omitted by older clients and when nil; anything but a Bool reads as nil, never fails the attach.
    @Test func attachCarriesStills() throws {
        let plain = BrowserMediaAttachParams(tabID: tab, maxPixels: 4096, maxFps: 30, codecs: [.h264])
        #expect(try json(plain) == #"{"codecs":[2],"maxFps":30,"maxPixels":4096,"tabID":"mac:t1"}"#)
        var asking = plain
        asking.stills = true
        #expect(try json(asking) == #"{"codecs":[2],"maxFps":30,"maxPixels":4096,"stills":true,"tabID":"mac:t1"}"#)
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(json(asking).utf8)) == asking)
        let odd = #"{"codecs":[2],"maxFps":30,"maxPixels":4096,"stills":"yes","tabID":"mac:t1"}"#
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(odd.utf8)) == plain)
    }

    @Test func unknownNumericCodecsDroppedNonNumericRejected() throws {
        let raw = #"{"tabID":"mac:t1","maxPixels":4096,"maxFps":30,"codecs":[9,2,"x"]}"#
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(raw.utf8)) }
        let ok = #"{"tabID":"mac:t1","maxPixels":4096,"maxFps":30,"codecs":[9,2]}"#
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(ok.utf8)).codecs == [.h264])
    }

    /// 262 (#1528): full colour is asked for in the codec list; an older daemon drops the unknown 3 and answers H.264.
    @Test func fullColourIsACodec() throws {
        let params = BrowserMediaAttachParams(tabID: tab, maxPixels: 4096, maxFps: 30, codecs: [.hevc444, .h264])
        let text = try json(params)
        #expect(text == #"{"codecs":[3,2],"maxFps":30,"maxPixels":4096,"tabID":"mac:t1"}"#)
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(text.utf8)) == params)
        let config = SimulatorLaneMessage.config(codec: .hevc444, pixelWidth: 4, pixelHeight: 2, displayScale: 1, orientationDegrees: 0,
                                                 epoch: 1, parameterSets: [Data([1]), Data([2]), Data([3])])
        let data = try #require(TerminalData(frame: config.frame(streamID: 0x4000_0001)))
        #expect(SimulatorLaneMessage(data: data) == config)
    }

    @Test func attachParamsHostileInput() {
        for raw in [
            #"{"tabID":"mac:t1","maxFps":30,"codecs":[2]}"#,
            #"{"tabID":"mac:t1","maxPixels":4096,"codecs":[2]}"#,
            #"{"tabID":"mac:t1","maxPixels":4096,"maxFps":30}"#,
            #"{"tabID":"mac:t1","maxPixels":"4096","maxFps":30,"codecs":[2]}"#,
            #"{"tabID":"mac:t1","maxPixels":4096,"maxFps":30,"codecs":[300]}"#,
            #"{"tabID":"mac:t1","maxPixels":4096,"maxFps":30,"codecs":[-1]}"#,
            #"{"tabID":"mac:t1","maxPixels":4096.5,"maxFps":30,"codecs":[2]}"#,
            #"{"maxPixels":4096,"maxFps":30,"codecs":[2]}"#,
        ] {
            #expect(throws: (any Error).self, "\(raw)") {
                try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(raw.utf8))
            }
        }
    }

    @Test func attachParamsRangesAndCodecOrder() throws {
        #expect(BrowserMediaAttachParams.maxPixelsRange == 4096...(4096 * 2304))
        #expect(BrowserMediaAttachParams.fpsRange == 1...60)
        let params = BrowserMediaAttachParams(tabID: tab, maxPixels: 4096, maxFps: 1, codecs: [.hevc, .h264])
        let text = try json(params)
        #expect(text.contains(#""codecs":[1,2]"#))
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(text.utf8)) == params)
        let empty = #"{"tabID":"mac:t1","maxPixels":4096,"maxFps":30,"codecs":[]}"#
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaAttachParams.self, from: Data(empty.utf8)).codecs.isEmpty)
    }

    @Test func resultsAndEndedEnvelopeRoundTrip() throws {
        for response in [Response.browserMedia(BrowserMediaAttached(streamID: 0x4000_0003, epoch: 2)),
                         Response.browserSelection(BrowserSelection(text: "héllo"))] {
            let data = try PercolatorJSON.encoder().encode(Envelope.response(id: 4, response))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .response(id: 4, response))
        }
        let ended = Envelope.browserMediaEnded(BrowserMediaEnded(tabID: tab, streamID: 0x4000_0003, reason: .tabGone))
        #expect(try json(ended).contains(#""type":"browser.media.ended""#))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(ended)) == ended)
    }

    @Test func resultKindStringsArePinned() throws {
        let media = try json(Envelope.response(id: 1, .browserMedia(BrowserMediaAttached(streamID: 1, epoch: 2))))
        #expect(media.contains(#""kind":"browserMedia""#))
        let selection = try json(Envelope.response(id: 1, .browserSelection(BrowserSelection(text: ""))))
        #expect(selection.contains(#""kind":"browserSelection""#))
        #expect(BrowserSelection.maxBytes == 1 << 20)
    }

    @Test func endedEnvelopeHostileInput() {
        for raw in [
            #"{"type":"browser.media.ended"}"#,
            #"{"type":"browser.media.ended","payload":{"tabID":"mac:t1","reason":"detached"}}"#,
            #"{"type":"browser.media.ended","payload":{"tabID":"mac:t1","streamID":-1,"reason":"detached"}}"#,
            #"{"type":"browser.media.ended","payload":{"tabID":"mac:t1","streamID":4294967296,"reason":"detached"}}"#,
            #"{"type":"browser.media.ended","payload":{"tabID":"mac:t1","streamID":1,"reason":7}}"#,
        ] {
            #expect(throws: (any Error).self, "\(raw)") {
                try PercolatorJSON.decoder().decode(Envelope.self, from: Data(raw.utf8))
            }
        }
    }

    @Test func unknownEndReasonReadsStopped() throws {
        let raw = #"{"tabID":"mac:t1","streamID":1073741827,"reason":"meteor"}"#
        #expect(try PercolatorJSON.decoder().decode(BrowserMediaEnded.self, from: Data(raw.utf8)).reason == .stopped)
        for reason in BrowserMediaEndReason.allCases {
            let ended = BrowserMediaEnded(tabID: tab, streamID: 1, reason: reason)
            #expect(try PercolatorJSON.decoder().decode(BrowserMediaEnded.self, from: PercolatorJSON.encoder().encode(ended)) == ended)
        }
    }

    @Test func inputParamsArgsOptionalAndRemoteRoundTrips() throws {
        let old = #"{"tabID":"mac:t1","args":{"type":"focus","on":"true"}}"#
        #expect(try PercolatorJSON.decoder().decode(BrowserInputParams.self, from: Data(old.utf8)).remote == nil)
        let remoteOnly = #"{"tabID":"mac:t1","remote":{"kind":"copy"}}"#
        let decoded = try PercolatorJSON.decoder().decode(BrowserInputParams.self, from: Data(remoteOnly.utf8))
        #expect(decoded.args.isEmpty && decoded.remote == .copy)
        let params = BrowserInputParams(tabID: tab, remote: .mouse(.init(type: .down, button: .left, x: 0.5, y: 0.25, clicks: 1, modifiers: 0)))
        #expect(try PercolatorJSON.decoder().decode(BrowserInputParams.self, from: PercolatorJSON.encoder().encode(params)) == params)
    }

    @Test func v73InputParamsEncodeByteIdentical() throws {
        let params = BrowserInputParams(tabID: tab, args: ["type": "focus"])
        let text = try json(params)
        #expect(!text.contains("remote"))
        #expect(text.contains(#""args":{"type":"focus"}"#))
    }

    @Test func inputParamsWithNeitherArgsNorRemoteDecodeEmpty() throws {
        let params = try PercolatorJSON.decoder().decode(BrowserInputParams.self, from: Data(#"{"tabID":"mac:t1"}"#.utf8))
        #expect(params.args.isEmpty && params.remote == nil)
    }

    @Test func inputParamsRejectBadRemote() {
        for raw in [
            #"{"tabID":"mac:t1","remote":{"kind":"drag"}}"#,
            #"{"tabID":"mac:t1","remote":"copy"}"#,
            #"{"tabID":"mac:t1","args":["x"]}"#,
            #"{"args":{},"remote":{"kind":"copy"}}"#,
        ] {
            #expect(throws: (any Error).self, "\(raw)") {
                try PercolatorJSON.decoder().decode(BrowserInputParams.self, from: Data(raw.utf8))
            }
        }
    }
}
