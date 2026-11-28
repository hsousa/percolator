import PercolatorClient
import PercolatorProtocol
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The composer's attachments (#130): + menu, ⌘V, drop and the strip's clicks. The draft (`ComposerDraft`, the host's,
/// outliving this view) holds the attachments, the kept press and the sends; decisions are `ComposerAttachmentFlow`'s.
extension Composer {
    /// The + menu: Add Files… (⇧⌘A, also without opening the menu while this field is focused) and Paste Image.
    var attachMenu: some View {
        Menu {
            Button(action: addFiles) { Text("Add Files…", bundle: .module) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .accessibilityIdentifier("composer-add-files")
            Button(action: pasteImage) { Text("Paste Image", bundle: .module) }
                .disabled(!canPasteImage)
                .accessibilityIdentifier("composer-paste-image")
        } label: {
            Label { Text("Attach", bundle: .module) } icon: { Image(systemName: "plus") }
        }
        .menuStyle(.button).buttonStyle(.plain).labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
        .font(.body.weight(.semibold)).composerCircle()
        .disabled(isDisabled)
        .help(Text("Attach files or images", bundle: .module))
        .accessibilityIdentifier("composer-add")
        #if os(macOS)
        // The pasteboard is read again as the pointer reaches the button, so the menu opens with a current Paste Image.
        .onHover { if $0 { canPasteImage = AttachmentPasteboard.system.hasAttachable } }
        .onAppear { canPasteImage = AttachmentPasteboard.system.hasAttachable }
        #endif
        .background {
            // ⇧⌘A without opening the menu, only for the focused composer (one per window). A hidden view's shortcut
            // doesn't fire: zero size and transparent instead.
            if focus.wrappedValue {
                Button(action: addFiles) { EmptyView() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(isDisabled)
                    .buttonStyle(.plain).frame(width: 0, height: 0).opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    /// ⌘V while the field is focused (laid over the field: `ComposerPasteMonitor.takesPaste` checks it is this field's).
    @ViewBuilder var pasteMonitor: some View {
        #if os(macOS)
        if attachmentsInput != nil {
            ComposerPasteMonitor(isActive: focus.wrappedValue && !isDisabled) { attach($0) }
                .accessibilityHidden(true)
        }
        #else
        // iOS paste: the UIKit composer twin (#437).
        EmptyView()
        #endif
    }

    /// Files and images dropped anywhere on the composer, the field included (laid over the whole capsule; see
    /// `ComposerDropTarget` for why not `dropDestination`).
    @ViewBuilder var dropTarget: some View {
        #if os(macOS)
        if attachmentsInput != nil {
            ComposerDropTarget(isEnabled: canAttach) { dropTargeted = $0 && canAttach } onDrop: { dropped in
                let folders = dropped.skippedFolders ? String(localized: "Folders can't be attached.", bundle: .module) : nil
                attach(AttachmentDropItem.sources(dropped.items), notice: folders)
            }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #else
        // iOS drop: the UIKit composer twin (#437).
        EmptyView()
        #endif
    }

    /// The file picker and Quick Look.
    func attachmentHandling(_ content: some View) -> some View {
        content
            .fileImporter(isPresented: importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { attach(urls.map { .file($0) }) }
            }
            .quickLookPreview(previewURL)
    }

    /// The file picker and Quick Look are per agent (`ComposerModel`).
    private var importing: Binding<Bool> {
        Binding(get: { model.importing }, set: { [model] in model.importing = $0 })
    }

    var previewURL: Binding<URL?> {
        Binding(get: { model.previewURL }, set: { [model] in model.previewURL = $0 })
    }

    private var canAttach: Bool { attachmentsInput != nil && !isDisabled }

    func addFiles() {
        guard canAttach else { return }
        if let url = attachmentsInput?.testAttachFile { attach([.file(url)]) } else { model.importing = true }
    }

    func pasteImage() {
        #if os(macOS)
        let sources = AttachmentPasteboard.system.sources()
        #else
        // iOS pasteboard: the UIKit composer twin (#437).
        let sources: [UploadSource] = []
        #endif
        if sources.isEmpty {
            raise(.attachment(String(localized: "The clipboard has no image or file to attach.", bundle: .module)))
        } else {
            attach(sources)
        }
    }

    /// Describes the sources off the main actor (a file's size is a stat), then adds each, starting its upload and putting
    /// its token at the caret, in order. `extra` (a drop's left-out folders) shows unless the attach raises its own notice.
    func attach(_ sources: [UploadSource], notice extra: String? = nil) {
        guard canAttach else { return }
        guard !sources.isEmpty else {
            if let extra { raise(.attachment(extra)) }
            return
        }
        // The agent's model and draft, even when the composer shows another agent by the time the sources are described.
        let (model, target) = (model, target)
        Task {
            let described = await ComposerAttachmentFlow.describe(sources)
            guard let draft = target.draft, !isDisabled else { return }
            var result: ComposerAttachmentFlow.Attached?
            model.replaceText(in: target) {
                let current = model.text(in: target)
                let attached = draft.attach(described, text: current, selection: model.selection(in: current).indexRange(in: current))
                result = attached
                return attached.text
            }
            if let after = result?.selection { model.setSelection(after, in: target) }
            if let message = result?.notice ?? extra { model.raise(.attachment(message), in: target) }
            focus.wrappedValue = true
        }
    }

    /// A notice raised together with a text change the composer made (attach, Edit): that change doesn't dismiss it.
    func raise(_ raised: ComposerNotice) {
        model.raise(raised, in: target)
    }

    func insertAtCaret(_ token: String) {
        let result = ComposerTokenInsertion.insert(token, into: text, replacing: selection.indexRange(in: text))
        model.setText(result.text, in: target)
        model.setSelection(ComposerSelection(insertionPoint: result.caret, in: result.text), in: target)
        focus.wrappedValue = true
    }

    /// The strip's ×: the item and every token of it go; a running upload is cancelled.
    func removeAttachment(_ number: Int) {
        guard let draft else { return }
        model.replaceText(in: target) { draft.remove(number, from: text) }
    }

    func clickAttachment(_ item: ComposerAttachments.Item, _ action: AttachmentChip.ClickAction) {
        switch action {
        case .insertToken: insertAtCaret(item.tokenText)
        case .retry: if let token = item.token { draft?.uploads.retry(token) }
        case .quickLook:
            guard let input = attachmentsInput else { return }
            let source = item.token.flatMap { input.draft.uploads.source(of: $0) }
            AttachmentQuickLook.show(previewURL) { await input.previewFile(item, source) }
        case .none: break
        }
    }

    func markMissing(_ id: AttachmentID) { draft?.markMissing(id) }

    /// Ready → sends now; waiting for uploads → the draft keeps the press until they finish (even with this view gone).
    func sendOrWait(_ prompt: String) {
        guard let draft else {
            sendPrompt(prompt, attachments: [])
            return
        }
        if case .send(let outgoing) = draft.press(prompt, declining: session.pendingRequestID) { sendPrompt(prompt, attachments: outgoing) }
    }
}
