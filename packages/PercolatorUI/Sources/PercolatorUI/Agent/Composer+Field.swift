import CoreGraphics
import PercolatorClient
import SwiftUI

/// The composer's text field (#270): `ComposerTextView`, attachment tokens drawn as chips, bound to `text` (model string)
/// and `selection` (model offsets). Keys: ↑ ↓ Tab ⇧⇥ Esc Return reach `handleSlashKey` first (↑/↓ it leaves: the prompt
/// history, `handleHistoryKey`, #613) (⇧⇥ then cycles the permission mode, #1072); an Esc it leaves interrupts a
/// running turn (`ComposerState.escapeAction`; in full screen it leaves full screen, #895), else goes up the responder
/// chain; a Return it leaves sends only while no popover shows (Return with the popover up and a pick refused, a command
/// in flight, sends nothing; after a pick runs the popover stays dismissed on its text, so a later Return sends and
/// `canSend` refuses while it runs).
extension Composer {
    /// Disabled (an unavailable provider) dims the field, as the plain `TextField` dimmed its text.
    static func fieldOpacity(isDisabled: Bool) -> Double { isDisabled ? 0.5 : 1 }

    /// The field's placeholder: what to type, or why nothing can be (#235).
    static func placeholder(for disabled: ComposerDisabledReason?) -> String {
        switch disabled {
        case .providerUnavailable?: String(localized: "This agent's provider isn't available", bundle: .module)
        case nil: String(localized: "Message the agent", bundle: .module)
        }
    }

    /// Both platforms have the text field (iOS: the UITextView twin, #1075).
    static let hasField = true

    /// `slashAnchor`: the model UTF-16 offset of the popover's token `/` while it shows (the field reports where it is, #280).
    @ViewBuilder func field(slashAnchor: Int?) -> some View {
        #if os(macOS)
        ComposerTextView(
            text: textBinding, selection: selectionBinding, owner: model,
            placeholder: Self.placeholder(for: disabled),
            isDisabled: isDisabled,
            chipStyles: ComposerChipStyles.styles(attachments: attachments, text: text, thumbnails: chipThumbnails.mapValues(\.image)),
            commands: tintedCommands,
            focus: focus,
            onSubmit: { if SlashPopoverRules.submitsOnReturn(popoverShowing: slashRows != nil) { send() } },
            onKey: { handleBackgroundKey($0) || handleAfterTurnKey($0) || handleSlashKey($0) || handleHistoryKey($0) || handleModeKey($0) || handleEscape($0) },
            anchorOffset: slashAnchor,
            onAnchor: { slashAnchorReport = $0 },
            typeAhead: typeAhead, typeAheadKeptDigits: typeAheadKeptDigits,
            typeAheadClaimsClicks: typeAheadClaimsClicks, surfaceHasFocus: surfaceHasFocus)
            .opacity(Self.fieldOpacity(isDisabled: isDisabled))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { slashFrames.field = $0 }
            .background { pasteMonitor }
            .task(id: chipThumbnailKey) { await loadChipThumbnails() }
        #else
        // The UITextView twin (#1075).
        ComposerTextView(
            text: textBinding, selection: selectionBinding, owner: model,
            placeholder: Self.placeholder(for: disabled),
            isDisabled: isDisabled,
            chipStyles: ComposerChipStyles.styles(attachments: attachments, text: text, thumbnails: chipThumbnails.mapValues(\.image)),
            commands: tintedCommands,
            focus: focus,
            onSubmit: { if SlashPopoverRules.submitsOnReturn(popoverShowing: slashRows != nil) { send() } },
            onKey: { handleBackgroundKey($0) || handleAfterTurnKey($0) || handleSlashKey($0) || handleHistoryKey($0) || handleEscape($0) },
            anchorOffset: slashAnchor,
            onAnchor: { slashAnchorReport = $0 },
            typeAhead: typeAhead, typeAheadKeptDigits: typeAheadKeptDigits,
            typeAheadClaimsClicks: typeAheadClaimsClicks, surfaceHasFocus: surfaceHasFocus,
            onPasteAttachments: attachmentsInput != nil && !isDisabled ? { paste($0) } : nil)
            .opacity(Self.fieldOpacity(isDisabled: isDisabled))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { slashFrames.field = $0 }
            .task(id: chipThumbnailKey) { await loadChipThumbnails() }
        #endif
    }

    private var chipThumbnailKey: [ComposerChipThumbnails.Key] {
        guard let input = attachmentsInput else { return [] }
        return ComposerChipThumbnails.key(items: attachments.items) { input.draft.uploads.source(of: $0) }
    }

    /// Decodes each image item's local original off the main actor (chip size ×3); items without one draw the icon.
    private func loadChipThumbnails() async {
        guard let input = attachmentsInput else {
            chipThumbnails = [:]
            return
        }
        let plan = ComposerChipThumbnails.plan(items: attachments.items, existing: chipThumbnails) { input.draft.uploads.source(of: $0) }
        var loaded = plan.reused
        let pixels = Int(ComposerChipImage.iconSide * 3)
        for job in plan.jobs {
            let decoded = await HighlightedText.cancellable { DecodedThumbnail(image: ComposerChipThumbnails.decode(job.source, maxPixels: pixels)) }
            guard !Task.isCancelled else { return }
            if let image = decoded?.image { loaded[job.number] = ComposerChipThumbnails.Entry(token: job.token, image: image) }
        }
        chipThumbnails = loaded
    }
}

/// A decoded thumbnail handed from the decoding task to the main actor (`CGImage` is `Sendable`).
private struct DecodedThumbnail: Sendable {
    let image: CGImage?
}
