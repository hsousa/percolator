import Foundation

/// `browser.media.attach` (#317, v74): a viewer asks for a tab as video. `maxPixels` = its pixel budget (encoded
/// w x h <= it), `maxFps` its frame rate, `codecs` in preference order (unknown raw values dropped): h264 is
/// required, hevc444 (259, #1528) allows full colour while the link carries it; each lane `config` names the one in use.
public struct BrowserMediaAttachParams: Codable, Hashable, Sendable {
    public static let maxPixelsRange = 4096...(4096 * 2304)
    public static let fpsRange = 1...60
    public var tabID: BrowserTabID
    public var maxPixels: Int
    public var maxFps: Int
    public var codecs: [SimulatorCodec]
    /// v83 (#416): nil = the page; an unknown value fails decoding.
    public var surface: BrowserSurface?
    /// v219 (#1521): the viewer takes lossless stills of a settled page (lane `still`, content ids on frames). nil = no.
    public var stills: Bool?

    public init(tabID: BrowserTabID, maxPixels: Int, maxFps: Int, codecs: [SimulatorCodec], surface: BrowserSurface? = nil,
                stills: Bool? = nil) {
        self.tabID = tabID
        self.maxPixels = maxPixels
        self.maxFps = maxFps
        self.codecs = codecs
        self.surface = surface
        self.stills = stills
    }

    private enum CodingKeys: String, CodingKey { case tabID, maxPixels, maxFps, codecs, surface, stills }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tabID = try c.decode(BrowserTabID.self, forKey: .tabID)
        maxPixels = try c.decode(Int.self, forKey: .maxPixels)
        maxFps = try c.decode(Int.self, forKey: .maxFps)
        codecs = try c.decode([UInt8].self, forKey: .codecs).compactMap(SimulatorCodec.init(rawValue:))
        surface = try c.decodeIfPresent(BrowserSurface.self, forKey: .surface)
        stills = try? c.decodeIfPresent(Bool.self, forKey: .stills)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tabID, forKey: .tabID)
        try c.encode(maxPixels, forKey: .maxPixels)
        try c.encode(maxFps, forKey: .maxFps)
        try c.encode(codecs.map(\.rawValue), forKey: .codecs)
        try c.encodeIfPresent(surface, forKey: .surface)
        try c.encodeIfPresent(stills, forKey: .stills)
    }
}

public struct BrowserMediaDetachParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    /// v90 (#418): the surface whose stream goes (nil = the page); an unknown value fails decoding (never detaches the page).
    public var surface: BrowserSurface?

    public init(tabID: BrowserTabID, surface: BrowserSurface? = nil) {
        self.tabID = tabID
        self.surface = surface
    }
}

/// Answer to `browser.media.attach`: the video stream (class 01, `SimulatorWire.isVideoStream`) and the epoch the
/// client's lane `start` must carry.
public struct BrowserMediaAttached: Codable, Hashable, Sendable {
    public var streamID: UInt32
    public var epoch: UInt32
    public init(streamID: UInt32, epoch: UInt32) {
        self.streamID = streamID
        self.epoch = epoch
    }
}

public enum BrowserMediaEndReason: String, Codable, Hashable, Sendable, CaseIterable {
    case detached, unsubscribed, tabGone, hostUnavailable, stalled, stopped

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .stopped
    }
}

/// The per-connection `browser.media.ended` envelope: the stream is gone (replaces a lane `stop`).
public struct BrowserMediaEnded: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var streamID: UInt32
    public var reason: BrowserMediaEndReason
    public init(tabID: BrowserTabID, streamID: UInt32, reason: BrowserMediaEndReason) {
        self.tabID = tabID
        self.streamID = streamID
        self.reason = reason
    }
}

/// Answer to a remote `copy`/`cut`: the page's selection (empty for none or a password field), <= `maxBytes` UTF-8.
public struct BrowserSelection: Codable, Hashable, Sendable {
    public static let maxBytes = 1 << 20
    public var text: String
    public init(text: String) { self.text = text }
}
