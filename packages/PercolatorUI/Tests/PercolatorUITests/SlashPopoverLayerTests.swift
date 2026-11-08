#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import PercolatorUI

/// `SlashPopoverLayer` hosted (#280): where the popover lands for each edge, and nothing drawn while the anchor is pending
/// (the first frame it shows is the anchored one).
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SlashPopoverLayerTests {
    /// `request` in the layer's own coordinates; the stand hands it over in global ones (the layer's global origin added,
    /// as the composer's global frames), once that origin is known.
    @Observable @MainActor final class Model {
        var request: SlashPopoverRequest?
        var origin: CGPoint?
        var frames: [CGRect] = []
        init(_ request: SlashPopoverRequest?) { self.request = request }
    }

    struct Stand: View {
        let model: Model
        var body: some View {
            SlashPopoverLayer(
                request: model.origin.flatMap { origin in model.request.map { Self.global($0, origin) } },
                onPopoverFrame: { model.frames.append($0) })
                .frame(width: 800, height: 800)
                .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { model.origin = $0 }
        }

        static func global(_ request: SlashPopoverRequest, _ origin: CGPoint) -> SlashPopoverRequest {
            let move = { (rect: CGRect) in rect.offsetBy(dx: origin.x, dy: origin.y) }
            return SlashPopoverRequest(
                capsule: move(request.capsule), field: move(request.field), anchor: request.anchor.offsetBy(dx: origin.x, dy: origin.y),
                rows: request.rows, providerName: request.providerName, highlighted: request.highlighted,
                onHover: request.onHover, onPick: request.onPick)
        }
    }

    final class Hosted {
        let window: NSWindow
        init(window: NSWindow) { self.window = window }
    }

    private func host(_ model: Model) -> Hosted {
        let host = NSHostingView(rootView: Stand(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        return Hosted(window: window)
    }

    private func request(capsule: CGRect, field: CGRect, anchor: SlashAnchor) -> SlashPopoverRequest {
        let rows = ["clear", "compact", "context"].map {
            SlashRow(name: $0, isNative: $0 == "clear", provider: "claude", detail: nil, matchedOffsets: [])
        }
        return SlashPopoverRequest(
            capsule: capsule, field: field, anchor: anchor, rows: rows, providerName: "Claude", highlighted: 0,
            onHover: { _ in }, onPick: { _ in })
    }

    private let inset = SlashPopoverPlacement.textInset, gap = SlashPopoverPlacement.gap

    @Test func aboveTheCapsuleByTheTokensSlash() async throws {
        let model = Model(request(
            capsule: CGRect(x: 100, y: 600, width: 600, height: 80), field: CGRect(x: 120, y: 616, width: 520, height: 20),
            anchor: .at(CGRect(x: 300, y: 616, width: 8, height: 20))))
        let hosted = host(model)
        defer { hosted.window.close() }
        try await ComposerTextViewBindingTests.settle { !model.frames.isEmpty }
        let frame = try #require(model.frames.last)
        #expect(abs(frame.minX - (300 - inset)) < 0.5)
        #expect(abs(frame.maxY - (600 - gap)) < 0.5, "its bottom `gap` above the capsule: \(frame) \(model.frames)")
        #expect(frame.height > 0)
    }

    @Test func belowTheTokensLineWhenThereIsNoRoomAbove() async throws {
        let model = Model(request(
            capsule: CGRect(x: 100, y: 40, width: 600, height: 80), field: CGRect(x: 120, y: 56, width: 520, height: 20),
            anchor: .at(CGRect(x: 300, y: 56, width: 8, height: 20))))
        let hosted = host(model)
        defer { hosted.window.close() }
        try await ComposerTextViewBindingTests.settle { !model.frames.isEmpty }
        let frame = try #require(model.frames.last)
        #expect(abs(frame.minY - (76 + gap)) < 0.5, "its top under the line: \(frame) \(model.frames)")
        #expect(abs(frame.minX - (300 - inset)) < 0.5)
        #expect(frame.height > 0)
    }

    @Test func nothingIsDrawnWhilePendingAndTheFirstFrameIsTheAnchoredOne() async throws {
        let capsule = CGRect(x: 100, y: 600, width: 600, height: 80), field = CGRect(x: 120, y: 616, width: 520, height: 20)
        let model = Model(request(capsule: capsule, field: field, anchor: .pending))
        let hosted = host(model)
        defer { hosted.window.close() }
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        model.request = request(capsule: capsule, field: field, anchor: .at(CGRect(x: 400, y: 616, width: 8, height: 20)))
        try await ComposerTextViewBindingTests.settle { !model.frames.isEmpty }
        let first = try #require(model.frames.first)
        #expect(abs(first.minX - (400 - inset)) < 0.5, "never drawn at the field's edge first")
        #expect(model.request?.isDrawn == true)
        #expect(request(capsule: capsule, field: field, anchor: .pending).isDrawn == false)
    }
}
#endif
