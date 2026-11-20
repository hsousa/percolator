import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PromptAttachmentRowTests {
    static func entry(_ number: Int, _ seed: String, info: Bool = true, kind: AttachmentKind = .image) -> PromptAttachment {
        let id = AttachmentID(hashing: Data(seed.utf8))
        return PromptAttachment(number: number, id: id, info: info ? AttachmentInfo(id: id, name: seed, kind: kind, mimeType: "image/png", size: 1) : nil)
    }

    @Test func badgesAreTheTokenNumbersEvenWithAGap() {
        // #1 was removed from the draft before sending.
        let items = PromptAttachmentRow.items([Self.entry(2, "b"), Self.entry(3, "c")])
        #expect(items.map(PromptAttachmentRow.badge) == ["#2", "#3"])
    }

    @Test func entriesWithoutInfoAndRepeatedNumbersAreSkipped() {
        let items = PromptAttachmentRow.items([Self.entry(1, "a", info: false), Self.entry(2, "b"), Self.entry(2, "c")])
        #expect(items.map(\.number) == [2])
        #expect(items.first?.info?.name == "b")
        #expect(PromptAttachmentRow.items(nil).isEmpty)
    }

    @Test func itemsKeepTheGivenOrderNotNumberOrder() {
        let items = PromptAttachmentRow.items([Self.entry(3, "c"), Self.entry(1, "a"), Self.entry(2, "b")])
        #expect(items.map(\.number) == [3, 1, 2])
    }

    @Test func aMissingAttachmentShowsAWarningAndCannotBeOpened() throws {
        let warning = AttachmentTile.warningSymbol
        #expect(AttachmentTile.face(kind: .image, isMissing: true, canLoad: true) == .placeholder(warning))
        #expect(AttachmentTile.face(kind: .file, isMissing: true, canLoad: true) == .file(warning))
        #expect(AttachmentTile.face(kind: .image, isMissing: false, canLoad: true) == .thumbnail)
        #expect(AttachmentTile.face(kind: .image, isMissing: false, canLoad: false) == .placeholder("photo"))
        #expect(AttachmentTile.face(kind: .file, isMissing: false, canLoad: true) == .file("doc"))
        #expect(!AttachmentTile.isInteractive(isMissing: true, canPreview: true))
        #expect(!AttachmentTile.isInteractive(isMissing: false, canPreview: false))
        #expect(AttachmentTile.isInteractive(isMissing: false, canPreview: true))
        let info = try #require(Self.entry(1, "gone").info)
        #expect(PromptAttachmentRow.help(for: info, missing: true) != PromptAttachmentRow.help(for: info, missing: false))
        #expect(PromptAttachmentRow.help(for: info, missing: false).hasPrefix("gone · "))
    }

    @Test func theAccessibilityLabelNamesTheFileAndItsNumberOnce() throws {
        let attachment = Self.entry(3, "shot.png")
        let label = PromptAttachmentRow.accessibilityLabel(for: try #require(attachment.info), attachment: attachment)
        #expect(label == "shot.png, #3")
    }

    /// The host answering `attachmentNotFound` reaches the tile through the thumbnail's `onMissing`, which the row turns into
    /// the missing face (the pure rules are above).
    @MainActor @Test func aStoredImageTheHostNoLongerHasReportsMissing() async throws {
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let previews = AttachmentPreviews { _, _ in throw ProtocolError(code: .attachmentNotFound, message: "gone") }
        let info = try #require(Self.entry(1, "gone").info)
        var reported = false
        let view = AttachmentThumbnail(agent: agent, info: info, side: 56, previews: previews, item: 1, onMissing: { reported = true })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 80, height: 80))
        defer { window.close() }
        #expect(await waitFor { window.contentView?.layoutSubtreeIfNeeded(); return reported })
    }

    // MARK: File chip layout

    /// Lays a file chip out in a window and reads the frames of its name, size and badge.
    @MainActor private func chipFrames(side: CGFloat, style: AttachmentChip.Style, name: String) async throws -> [AttachmentTile.Part: CGRect] {
        final class Box { var frames: [AttachmentTile.Part: CGRect] = [:] }
        let box = Box()
        let tile = AttachmentTile(
            agent: nil, kind: .file, name: name, size: 1_234_567, info: nil, side: side,
            badge: style == .plain ? "#12" : "! #12", badgeStyle: style)
        let root = tile.environment(\.attachmentTileReportsFrames, true)
            .onPreferenceChange(AttachmentTileFramesKey.self) { box.frames = $0 }.frame(width: 300, height: 100)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)
        defer { window.close() }
        _ = await waitFor { window.contentView?.layoutSubtreeIfNeeded(); return box.frames.count >= 3 }
        return box.frames
    }

    @Test func theGlyphLabelIsTheExtensionOrFILE() {
        #expect(AttachmentTile.extensionLabel(for: "a.pdf") == "PDF")
        #expect(AttachmentTile.extensionLabel(for: "archive.tar.gzip") == "GZIP")
        #expect(AttachmentTile.extensionLabel(for: "Makefile") == "FILE")
        #expect(AttachmentTile.extensionLabel(for: "") == "FILE")
    }

    @MainActor @Test(arguments: [56.0, 64.0], [AttachmentChip.Style.plain, .error, .detached])
    func aFileChipsNameSizeAndBadgeDoNotOverlapAndFitTheTile(side: Double, style: AttachmentChip.Style) async throws {
        for name in ["a-very-long-document-name-for-the-chip.pdf", "Makefile"] {
            try await expectChipFits(side: side, style: style, name: name)
        }
    }

    @MainActor private func expectChipFits(side: Double, style: AttachmentChip.Style, name: String) async throws {
        let frames = try await chipFrames(side: side, style: style, name: name)
        let name = try #require(frames[.name]), size = try #require(frames[.size]), badge = try #require(frames[.badge])
        #expect(!name.intersects(size) && !name.intersects(badge) && !size.intersects(badge), "\(frames)")
        let tile = CGRect(x: 0, y: 0, width: AttachmentTile.fileChipWidth, height: side)
        for frame in [name, size, badge] { #expect(tile.contains(frame), "\(frame) outside \(tile)") }
        // The badge ends the row, after the text.
        #expect(badge.minX >= max(name.maxX, size.maxX) - 0.5)
    }

    // MARK: Upload spinner (#584)

    /// The tile's size when offered more room than it needs, as the composer's attachment row offers it.
    @MainActor private func tileSize(kind: AttachmentKind, side: CGFloat, uploadFraction: Double?) -> CGSize {
        let tile = AttachmentTile(
            agent: nil, kind: kind, name: "report.pdf", size: 1_234, info: nil, side: side, badge: "#1",
            uploadFraction: uploadFraction)
        return NSHostingController(rootView: tile).sizeThatFits(in: CGSize(width: 300, height: 300))
    }

    @MainActor @Test(arguments: [AttachmentKind.file, .image], [56.0, 64.0])
    func anUploadingTileKeepsItsSize(kind: AttachmentKind, side: Double) {
        let idle = tileSize(kind: kind, side: side, uploadFraction: nil)
        let uploading = tileSize(kind: kind, side: side, uploadFraction: 0.5)
        #expect(uploading == idle, "uploading \(uploading), idle \(idle)")
        #expect(abs(Double(idle.height) - side) < 0.5, "idle \(idle), uploading \(uploading)")
    }

    // MARK: Rendered height (the SwiftUI row, `SwiftUIRowHeight`)

    @MainActor private func measured(_ message: UserMessage) throws -> Double {
        SwiftUIRowHeight.height(.prompt(message), width: 764)
    }

    private func message(_ text: String, _ attachments: [PromptAttachment]) -> UserMessage {
        UserMessage(id: "p", text: text, parentToolUseID: nil, attachments: attachments.isEmpty ? nil : attachments)
    }

    /// The row adds its height and the spacing to what the text alone measures.
    @MainActor @Test func oneAttachmentAddsItsRowAndSpacing() throws {
        let plain = try measured(message("hi", []))
        let with = try measured(message("hi", [Self.entry(1, "a")]))
        let added = PromptBubbleMetrics.attachmentRowHeight + PromptBubbleMetrics.attachmentRowSpacing
        #expect(abs((with - plain) - added) < 1, "rendered \(with - plain), expected \(added)")
    }

    @MainActor @Test func manyOverflowingAttachmentsStayOneRowTall() throws {
        let many = (1 ... 40).map { Self.entry($0, "f\($0)", kind: $0.isMultiple(of: 2) ? .file : .image) }
        let one = try measured(message("hi", [Self.entry(1, "a")]))
        let lots = try measured(message("hi", many))
        #expect(abs(lots - one) < 1, "40 attachments rendered \(lots), one \(one)")
    }

    @MainActor @Test func aClampedLongPromptKeepsItsAttachmentRowBelowTheClamp() throws {
        let long = (0 ..< 120).map { "line \($0)" }.joined(separator: "\n")
        let plain = try measured(message(long, []))
        let with = try measured(message(long, [Self.entry(1, "a"), Self.entry(2, "b")]))
        let added = PromptBubbleMetrics.attachmentRowHeight + PromptBubbleMetrics.attachmentRowSpacing
        #expect(abs((with - plain) - added) < 1, "rendered \(with - plain), expected \(added)")
    }

}
