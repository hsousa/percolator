import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// How one strip item presents (#130): its badge, accessibility value, tooltip and what a click does. An error (upload
/// failed, too large, missing) wins over detached.
struct AttachmentChip: Equatable {
    enum Style: Equatable { case plain, detached, error }
    enum ClickAction: Equatable { case quickLook, insertToken, retry, none }

    let badge: String
    let badgeStyle: Style
    let accessibilityValue: String
    let tooltip: String
    let clickAction: ClickAction

    /// `pixels`: an image's size, once its thumbnail knows it (a tooltip line after the name).
    init(item: ComposerAttachments.Item, placement: ComposerAttachments.Placement, pixels: PixelSize? = nil) {
        let size = item.info?.size ?? item.size
        let details = [item.info?.name ?? item.name, item.imageSize.map(AttachmentSizeMenu.name), pixels?.label, size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }]
            .compactMap { $0 }
        func lines(_ extra: String?) -> String { (details + [extra].compactMap { $0 }).joined(separator: "\n") }
        switch (item.state, placement) {
        case (.failed(let failure), _):
            badge = "! #\(item.number)"; badgeStyle = .error; accessibilityValue = "error"
            tooltip = lines(Self.reason(failure))
            clickAction = Self.retries(failure) ? .retry : .none
        case (.missing, _):
            badge = "! #\(item.number)"; badgeStyle = .error; accessibilityValue = "error"
            tooltip = lines(String(localized: "The host no longer has this attachment. Remove it and attach it again.", bundle: .module))
            clickAction = .none
        case (.uploading, _):
            badge = "#\(item.number)"; badgeStyle = placement == .detached ? .detached : .plain; accessibilityValue = "uploading"
            tooltip = lines(String(localized: "Uploading…", bundle: .module))
            clickAction = placement == .detached ? .insertToken : .none
        case (.ready, .detached):
            badge = "⚠ #\(item.number)"; badgeStyle = .detached; accessibilityValue = "detached"
            tooltip = lines(Self.detachedHint)
            clickAction = .insertToken
        case (.ready, .placed):
            badge = "#\(item.number)"; badgeStyle = .plain; accessibilityValue = "placed"
            tooltip = lines(nil)
            clickAction = .quickLook
        }
    }

    static var detachedHint: String {
        String(localized: "Not in the message — it won't be sent. Paste its token back, or click to put it at the cursor.", bundle: .module)
    }

    /// A failed upload retries from its source on click, except one too large (it would fail again).
    static func retries(_ failure: UploadFailure) -> Bool {
        switch failure {
        case .connectionLost, .unreadable, .refused: true
        case .tooLarge, .missing: false
        }
    }

    static func reason(_ failure: UploadFailure) -> String {
        switch failure {
        case .tooLarge: String(localized: "This file is larger than 512 MB.", bundle: .module)
        case .connectionLost: String(localized: "The upload stopped when the connection dropped. Click to try again.", bundle: .module)
        case .unreadable: String(localized: "The file can't be read. Click to try again.", bundle: .module)
        case .missing: String(localized: "The host no longer has this attachment.", bundle: .module)
        case .refused(let message): message + " " + String(localized: "Click to try again.", bundle: .module)
        }
    }

    /// "3 attachments · 6.9 MB", or "2 of 3 attachments · 4.1 MB" when some won't be sent (bytes = what will be).
    static func totalLabel(_ total: ComposerAttachments.Total) -> String {
        let bytes = ByteCountFormatter.string(fromByteCount: total.bytes, countStyle: .file)
        let noun = total.of == 1 ? "attachment" : "attachments"
        return total.count == total.of ? "\(total.count) \(noun) · \(bytes)" : "\(total.count) of \(total.of) \(noun) · \(bytes)"
    }
}

/// The composer's attachments above its field (`attachment-strip`): thumbnails or file chips with `#n` badges, then the
/// total of what will be sent (`attachment-total`).
struct AttachmentStrip: View {
    let agent: AgentID
    let attachments: ComposerAttachments
    let text: String
    let previews: AttachmentPreviews?
    /// An item's local original while the upload still has it (thumbnails come from it, not the host).
    let source: (ComposerAttachments.Item) -> UploadSource?
    /// An image's Size menu (#271); nil: none.
    var sizeMenu: (ComposerAttachments.Item) -> AttachmentSizeMenu? = { _ in nil }
    let onClick: (ComposerAttachments.Item, AttachmentChip.ClickAction) -> Void
    let onRemove: (Int) -> Void
    let onMissing: (AttachmentID) -> Void
    var onResize: (Int, ImageSizePreset) -> Void = { _, _ in }

    var body: some View {
        let placement = attachments.placement(in: text)
        HStack(alignment: .bottom, spacing: Spacing.s) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.s) {
                    ForEach(attachments.items) { item in
                        AttachmentStripItem(
                            agent: agent, item: item, placement: placement[item.number] ?? .detached, previews: previews,
                            source: source(item), sizeMenu: sizeMenu(item), onClick: onClick, onRemove: onRemove, onMissing: onMissing,
                            onResize: onResize)
                    }
                }
                .padding(.top, Spacing.xs)
            }
            Text(verbatim: AttachmentChip.totalLabel(attachments.total(text)))
                .font(.caption).foregroundStyle(.secondary).fixedSize()
                .accessibilityIdentifier("attachment-total")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("attachment-strip")
    }
}

private struct AttachmentStripItem: View {
    static let side: CGFloat = 64

    let agent: AgentID
    let item: ComposerAttachments.Item
    let placement: ComposerAttachments.Placement
    let previews: AttachmentPreviews?
    let source: UploadSource?
    let sizeMenu: AttachmentSizeMenu?
    let onClick: (ComposerAttachments.Item, AttachmentChip.ClickAction) -> Void
    let onRemove: (Int) -> Void
    let onMissing: (AttachmentID) -> Void
    let onResize: (Int, ImageSizePreset) -> Void
    @State private var hovering = false
    @State private var pixels: PixelSize?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chip: AttachmentChip { AttachmentChip(item: item, placement: placement, pixels: pixels) }

    var body: some View {
        let chip = chip
        Button { onClick(item, chip.clickAction) } label: {
            tile(chip)
        }
        .buttonStyle(.plain)
        .help(chip.tooltip)
        .contextMenu { menu }
        // On the tile button, not a `.contain` wrapper: macOS reports no AXValue for a group, so the state would be lost.
        .accessibilityLabel(Text(verbatim: "\(item.info?.name ?? item.name), \(chip.badge)"))
        .accessibilityIdentifier("attachment-\(item.number)")
        .accessibilityValue(Text(verbatim: chip.accessibilityValue))
        .overlay(alignment: .topTrailing) {
            // Always in the accessibility tree (UI tests find it by id); shown on hover.
            Button { onRemove(item.number) } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain).padding(2)
            .opacity(hovering ? 1 : 0)
            .accessibilityLabel(Text("Remove attachment", bundle: .module))
            .accessibilityIdentifier("attachment-remove-\(item.number)")
        }
        .onHover { hovering = $0 }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hovering)
    }

    /// Size ▸ (images, #271) then Remove. Each preset is a checkmark toggle; ids `attachment-size-<preset>-<n>`.
    @ViewBuilder private var menu: some View {
        if let sizeMenu {
            Menu {
                if sizeMenu.available {
                    ForEach(sizeMenu.options) { option in
                        Toggle(isOn: Binding(
                            get: { option.preset == sizeMenu.current },
                            set: { if $0 { onResize(item.number, option.preset) } }
                        )) { Text(verbatim: option.label) }
                        .accessibilityIdentifier("attachment-size-\(option.preset.rawValue)-\(item.number)")
                    }
                } else {
                    Text(verbatim: AttachmentSizeMenu.unavailableNote)
                }
            } label: {
                Text("Size", bundle: .module)
            }
            .accessibilityIdentifier("attachment-size-\(item.number)")
            Divider()
        }
        Button { onRemove(item.number) } label: { Text("Remove", bundle: .module) }
    }

    private func tile(_ chip: AttachmentChip) -> AttachmentTile {
        var fraction: Double?
        if case .uploading(let progress) = item.state { fraction = progress }
        var isMissing = false
        if case .missing = item.state { isMissing = true }
        return AttachmentTile(
            agent: agent, kind: item.kind, name: item.info?.name ?? item.name, size: item.info?.size ?? item.size, info: item.info,
            side: Self.side, badge: chip.badge, badgeStyle: chip.badgeStyle, previews: previews, source: source, item: item.number,
            isMissing: isMissing, uploadFraction: fraction,
            onMissing: { item.info.map { onMissing($0.id) } }, onPixelSize: { pixels = $0 })
    }
}
