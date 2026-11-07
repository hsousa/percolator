import Foundation
import Testing
@testable import PercolatorProtocol

/// Binary frame layouts pinned per version: the terminal data-frame header and, from 53, the attachment upload frame
/// (#130). Split from `WireSurfaceTests.swift` (length limits).
extension WireSurfaceTests {
    /// Data-frame header: u32 BE stream ID + u64 BE offset (introduced with version 2).
    static let dataHeaderLengths: [Int: Int] = Dictionary(uniqueKeysWithValues: (2...70).map { ($0, 12) })
    /// Golden header bytes for `TerminalData(streamID: 1, offset: 0x0102030405060708, ...)`: field order and endianness.
    /// `TerminalTests.dataFrameHeaderIsPinned` asserts the same bytes from the codec's side.
    static let dataHeaderGolden: [Int: [UInt8]] = [
        2: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        3: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        4: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        5: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        6: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        7: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        8: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        9: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        10: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        11: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        12: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        13: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        14: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        15: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        16: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        17: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        18: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        19: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        20: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        21: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        22: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        23: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        24: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        25: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        26: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        27: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        28: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        29: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        30: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        31: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        32: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        33: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        34: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        35: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        36: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        37: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        38: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        39: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        40: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        41: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        42: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        43: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        44: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        45: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        46: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        47: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        48: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        49: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        50: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        51: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        52: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        53: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        54: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        55: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        56: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        57: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        58: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        59: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        60: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        61: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        62: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        63: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        64: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        65: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        66: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        67: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        68: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        69: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        70: [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
    ]

    @Test func currentVersionMatchesItsPinnedDataHeader() {
        #expect(Self.dataHeaderLengths[ProtocolVersion.current] == TerminalData.headerLength)
    }

    @Test func currentVersionMatchesItsPinnedDataHeaderBytes() {
        let frame = TerminalData(streamID: 1, offset: 0x0102_0304_0506_0708, bytes: Data([0xAA])).frame()
        #expect(Self.dataHeaderGolden[ProtocolVersion.current] == Array(frame.payload.prefix(TerminalData.headerLength)))
        #expect(Self.dataHeaderGolden[ProtocolVersion.current]?.count == Self.dataHeaderLengths[ProtocolVersion.current])
    }

    /// `FrameKind.upload` raw value + `UploadChunk` header (u32 BE upload ID, u64 BE offset); pinned from 53.
    static let uploadFrameGolden: [Int: [UInt8]] = [
        53: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        54: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        55: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        56: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        57: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        58: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        59: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        60: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        61: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        62: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        63: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        64: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        65: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        66: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        67: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        68: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        69: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
        70: [2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8],
    ]

    @Test func currentVersionMatchesItsPinnedUploadFrame() {
        let frame = UploadChunk(uploadID: 1, offset: 0x0102_0304_0506_0708, bytes: Data([0xAA])).frame()
        #expect(Self.uploadFrameGolden[ProtocolVersion.current] == [frame.kind.rawValue] + Array(frame.payload.prefix(UploadChunk.headerLength)))
    }
}
