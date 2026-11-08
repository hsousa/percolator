import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct AttachmentChipTests {
    static func item(_ state: ComposerAttachments.ItemState, kind: AttachmentKind = .image) -> ComposerAttachments.Item {
        var draft = ComposerAttachments()
        let token = UploadToken()
        var item = draft.add(name: "shot.png", kind: kind, size: 2048, token: token).item!
        item.state = state
        if state == .ready {
            item.info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "shot.png", kind: kind, mimeType: "image/png", size: 2048)
        }
        return item
    }

    @Test func placedReadyOpensQuickLook() {
        let chip = AttachmentChip(item: Self.item(.ready), placement: .placed)
        #expect(chip.badge == "#1" && chip.badgeStyle == .plain && chip.accessibilityValue == "placed" && chip.clickAction == .quickLook)
        #expect(chip.tooltip == "shot.png\n\(Self.bytes(2048))")
    }

    @Test func detachedIsMarkedAndInsertsItsToken() {
        let chip = AttachmentChip(item: Self.item(.ready), placement: .detached)
        #expect(chip.badge == "⚠ #1" && chip.badgeStyle == .detached && chip.accessibilityValue == "detached" && chip.clickAction == .insertToken)
        #expect(chip.tooltip.contains("Not in the message — it won't be sent. Paste its token back, or click to put it at the cursor."))
    }

    @Test func uploadingAndErrors() {
        #expect(AttachmentChip(item: Self.item(.uploading(0.3)), placement: .placed).accessibilityValue == "uploading")
        #expect(AttachmentChip(item: Self.item(.uploading(0.3)), placement: .placed).clickAction == .none)
        let failed = AttachmentChip(item: Self.item(.failed(.connectionLost)), placement: .placed)
        #expect(failed.badge == "! #1" && failed.badgeStyle == .error && failed.accessibilityValue == "error" && failed.clickAction == .retry)
        #expect(AttachmentChip(item: Self.item(.failed(.unreadable)), placement: .placed).clickAction == .retry)
        #expect(AttachmentChip(item: Self.item(.failed(.refused("No"))), placement: .placed).clickAction == .retry)
        #expect(AttachmentChip(item: Self.item(.failed(.tooLarge)), placement: .placed).clickAction == .none)
        #expect(AttachmentChip(item: Self.item(.failed(.tooLarge)), placement: .placed).tooltip.contains("larger than 512 MB"))
        #expect(AttachmentChip(item: Self.item(.missing), placement: .detached).accessibilityValue == "error") // error wins over detached
        #expect(AttachmentChip(item: Self.item(.missing), placement: .placed).clickAction == .none)
    }

    /// Sizes as the person's locale writes them ("6.9 MB" in English, "6,9 MB" in Portuguese).
    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    @Test func totalLabels() {
        #expect(AttachmentChip.totalLabel(.init(count: 3, bytes: 6_900_000, of: 3)) == "3 attachments · \(Self.bytes(6_900_000))")
        #expect(AttachmentChip.totalLabel(.init(count: 1, bytes: 1_000, of: 1)) == "1 attachment · \(Self.bytes(1_000))")
        #expect(AttachmentChip.totalLabel(.init(count: 2, bytes: 4_100_000, of: 3)) == "2 of 3 attachments · \(Self.bytes(4_100_000))")
        #expect(Self.bytes(6_900_000).hasPrefix("6") && Self.bytes(6_900_000).hasSuffix("9 MB"))
    }

    /// Placing an image and pixel size known: the size line comes after the name.
    @Test func pixelSizeJoinsTheTooltip() {
        let chip = AttachmentChip(item: Self.item(.ready), placement: .placed, pixels: PixelSize(width: 1920, height: 1080))
        #expect(chip.tooltip == "shot.png\n1920 × 1080\n\(Self.bytes(2048))")
    }
}
