#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Binary cards laid out off screen (#1153): an image card asks for its sides' bytes, another binary's header only their
/// sizes, a collapsed (deleted) image nothing. What each side then shows: `DiffBlobPresentationTests` + `DiffUITests`.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct DiffBlobCardTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    struct Call: Hashable {
        let path: String
        let side: DiffBlobSide
        let sizeOnly: Bool
    }

    /// A fixed summary; `blob` records each call and answers a PNG, throws for `broken.png`'s current side.
    @MainActor final class Source: DiffSource {
        let summary: DiffSummary?
        var phase = DiffPhase.live
        let files: [String: DiffFile] = [:]
        let failure: String? = nil
        let png: Data
        var calls: Set<Call> = []
        var answered = 0

        init(_ files: [DiffFileSummary], png: Data) {
            summary = DiffSummary(sessionID: DiffBlobCardTests.session, revision: 1, base: "HEAD", files: files, truncated: false)
            self.png = png
        }

        func load(_ path: String) async {}

        func blob(_ path: String, side: DiffBlobSide, sizeOnly: Bool) async throws -> DiffBlob? {
            calls.insert(Call(path: path, side: side, sizeOnly: sizeOnly))
            defer { answered += 1 }
            if path == "broken.png", side == .current { throw ProtocolError(code: .internalError, message: "Read failed") }
            let size = Int64(png.count) + (side == .current ? 10 : 0)
            return DiffBlob(sessionID: DiffBlobCardTests.session, path: path, side: side, size: size, data: sizeOnly ? nil : png)
        }
    }

    static func binary(_ path: String, _ status: DiffFileStatus = .modified) -> DiffFileSummary {
        DiffFileSummary(path: path, status: status, additions: 0, deletions: 0, isBinary: true, hash: "h-\(path)")
    }

    @Test func imageCardsAskForBytesBinaryRowsForSizesCollapsedCardsForNothing() async throws {
        let source = Source([
            Self.binary("art/a.png"), Self.binary("broken.png"), Self.binary("data.bin"), Self.binary("added.bin", .untracked),
            Self.binary("gone.png", .deleted),
        ], png: try DiffBlobPresentationTests.png(width: 8, height: 4))
        let host = NSHostingView(rootView: AnyView(DiffSurfaceView(source: source).frame(width: 900, height: 900)))
        let window = TestWindow(width: 900, height: 900)
        window.contentView = host
        window.show()
        defer { window.close() }
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return source.answered >= 7 })

        #expect(source.calls == [
            Call(path: "art/a.png", side: .base, sizeOnly: false), Call(path: "art/a.png", side: .current, sizeOnly: false),
            Call(path: "broken.png", side: .base, sizeOnly: false), Call(path: "broken.png", side: .current, sizeOnly: false),
            Call(path: "data.bin", side: .base, sizeOnly: true), Call(path: "data.bin", side: .current, sizeOnly: true),
            Call(path: "added.bin", side: .current, sizeOnly: true),
        ])
        // The deleted image starts collapsed: its card asks for nothing.
        #expect(await staysFalse(for: .milliseconds(200)) { host.layoutSubtreeIfNeeded(); return source.calls.contains { $0.path == "gone.png" } })
    }

    /// A blob view loads again when its file changes or the source comes back live (a read failed while reconnecting).
    @Test func aBlobViewReloadsOnAChangeOrOnComingBackLive() throws {
        let file = Self.binary("a.png")
        let source = Source([file], png: Data())
        let live = DiffBlobLoadKey(source: source, summary: file)
        #expect(DiffBlobLoadKey(source: source, summary: file) == live)
        #expect(DiffBlobLoadKey(source: source, summary: Self.binary("b.png")) != live)
        var edited = file
        edited.hash = "other"
        #expect(DiffBlobLoadKey(source: source, summary: edited) != live)
        source.phase = .reconnecting
        #expect(DiffBlobLoadKey(source: source, summary: file) != live)
        source.phase = .live
        #expect(DiffBlobLoadKey(source: source, summary: file) == live)
    }
}
#endif
