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
    init(item: ComposerAttachments.Item, placement: ComposerAttachments.Placement, pixels: PixelSize? = nil, image: UploadImage? = nil) {
        let size = AttachmentCardText.sentBytes(item: item, image: image)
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

/// The composer's attachments above its field (`attachment-strip`): one `AttachmentCard` each, then the
/// total of what will be sent (`attachment-total`).
struct AttachmentStrip: View {
    let agent: AgentID
    let attachments: ComposerAttachments
    let text: String
    let previews: AttachmentPreviews?
    /// An item's local original while the upload still has it (thumbnails come from it, not the host).
    let source: (ComposerAttachments.Item) -> UploadSource?
    /// An image upload's measured sizes (#271); nil: none (files, stored images).
    let image: (ComposerAttachments.Item) -> UploadImage?
    /// An image's Size menu (#271); nil: none.
    var sizeMenu: (ComposerAttachments.Item) -> AttachmentSizeMenu? = { _ in nil }
    let onClick: (ComposerAttachments.Item, AttachmentChip.ClickAction) -> Void
    let onRemove: (Int) -> Void
    let onMissing: (AttachmentID) -> Void
    var onResize: (Int, ImageSizePreset) -> Void = { _, _ in }
    @State private var fade = FadeEdges(leading: false, trailing: false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Which ends of the scrolling row hide more cards; those ends fade out instead of clipping a card mid-way.
    private struct FadeEdges: Equatable {
        var leading: Bool
        var trailing: Bool

        static func mask(_ edges: FadeEdges) -> some View {
            let width: CGFloat = 28
            return HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(edges.leading ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .black.opacity(edges.trailing ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
            }
        }
    }

    var body: some View {
        let placement = attachments.placement(in: text)
        HStack(alignment: .bottom, spacing: Spacing.s) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.xs) {
                    ForEach(attachments.items) { item in
                        AttachmentStripItem(
                            agent: agent, item: item, placement: placement[item.number] ?? .detached, previews: previews,
                            source: source(item), image: image(item), sizeMenu: sizeMenu(item), onClick: onClick, onRemove: onRemove,
                            onMissing: onMissing, onResize: onResize)
                    }
                }
            }
            .onScrollGeometryChange(for: FadeEdges.self) { geometry in
                FadeEdges(
                    leading: geometry.contentOffset.x > 1,
                    trailing: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1)
            } action: { _, new in withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { fade = new } }
            .mask(FadeEdges.mask(fade))
            Text(verbatim: AttachmentChip.totalLabel(attachments.total(text)))
                .font(.caption).foregroundStyle(.secondary).fixedSize()
                .accessibilityIdentifier("attachment-total")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("attachment-strip")
    }
}

private struct AttachmentStripItem: View {
    /// How far the remove badge reaches past the card's top trailing corner.
    static let overhang: CGFloat = 7
    /// `hitSlop`: how far around the badge a touch still removes.
    #if os(macOS)
    static let hasPointer = true
    static let hitSlop: CGFloat = 0
    #else
    static let hasPointer = false
    static let hitSlop: CGFloat = 8
    #endif

    let agent: AgentID
    let item: ComposerAttachments.Item
    let placement: ComposerAttachments.Placement
    let previews: AttachmentPreviews?
    let source: UploadSource?
    let image: UploadImage?
    let sizeMenu: AttachmentSizeMenu?
    let onClick: (ComposerAttachments.Item, AttachmentChip.ClickAction) -> Void
    let onRemove: (Int) -> Void
    let onMissing: (AttachmentID) -> Void
    let onResize: (Int, ImageSizePreset) -> Void
    @State private var hovering = false
    @State private var measured: MeasuredPixels?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pixels: PixelSize? { measured?.size(for: item) }

    private var chip: AttachmentChip {
        AttachmentChip(
            item: item, placement: placement,
            pixels: AttachmentCardText.sentPixels(item: item, image: image, thumbnail: pixels), image: image)
    }

    var body: some View {
        let chip = chip
        Button { onClick(item, chip.clickAction) } label: {
            AttachmentCard(
                agent: agent, item: item, style: chip.badgeStyle, image: image, previews: previews, source: source,
                thumbnail: pixels, onMissing: { item.info.map { onMissing($0.id) } },
                onPixelSize: { measured = MeasuredPixels(info: item.info?.id, size: $0) })
        }
        .buttonStyle(.plain)
        .help(chip.tooltip)
        .contextMenu { menu }
        // On the tile button, not a `.contain` wrapper: macOS reports no AXValue for a group, so the state would be lost.
        .accessibilityLabel(Text(verbatim: "\(item.info?.name ?? item.name), \(chip.badge)"))
        .accessibilityIdentifier("attachment-\(item.number)")
        .accessibilityValue(Text(verbatim: chip.accessibilityValue))
        .padding([.top, .trailing], Self.overhang)
        .overlay(alignment: .topTrailing) {
            // Always in the accessibility tree (UI tests find it by id); on a Mac shown on hover.
            Button { onRemove(item.number) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(.black.opacity(0.55), in: .circle)
                    // The whole square, larger where a finger taps.
                    .contentShape(Rectangle().inset(by: -Self.hitSlop))
            }
            .buttonStyle(.plain)
            .opacity(AttachmentCardText.showsRemove(hovering: hovering, hasPointer: Self.hasPointer) ? 1 : 0)
            .help(Text("Remove attachment", bundle: .module))
            .accessibilityLabel(Text("Remove attachment", bundle: .module))
            .accessibilityIdentifier("attachment-remove-\(item.number)")
        }
        // No `.contentShape` here: it widens the tile button's accessibility frame over the badge (not clickable).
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
}
