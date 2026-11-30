#if os(iOS)
import SwiftUI

/// Files and images dropped on the composer (#909; the Mac's is `ComposerDropTarget`). Takes a drop only when it carries
/// an attachable item (`AttachmentItemProviders.attachable`): text drags go on to the field, which takes no pictures
/// (`allowsEditingTextAttributes` off), so pictures and files dropped on the field land here too.
struct ComposerDropDelegate: DropDelegate {
    let isEnabled: Bool
    let targeted: @MainActor (Bool) -> Void
    let onDrop: @MainActor ([NSItemProvider]) -> Void

    private func attachable(_ info: DropInfo) -> [NSItemProvider] {
        isEnabled ? AttachmentItemProviders.attachable(info.itemProviders(for: [.item])) : []
    }

    func validateDrop(info: DropInfo) -> Bool { !attachable(info).isEmpty }

    func dropEntered(info: DropInfo) { targeted(validateDrop(info: info)) }

    func dropExited(info: DropInfo) { targeted(false) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted(false)
        let providers = attachable(info)
        guard !providers.isEmpty else { return false }
        onDrop(providers)
        return true
    }
}
#endif
