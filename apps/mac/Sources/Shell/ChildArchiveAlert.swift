import PercolatorClient
import SwiftUI

/// Archiving a parent with unfinished children (#1269): one of the shared `ChildArchivePrompt` questions (#1268) as the
/// window's alert, its buttons in order, each answer added to the request so far. One modifier per `kind`, so the
/// second question presents while the first still dismisses. Ids `archive-children-<keep|archive|discard|cancel>`.
struct ChildArchiveAlert: ViewModifier {
    let kind: ChildArchivePrompt.Kind
    let scene: SceneModel
    let answer: (ArchiveFlow.Answer, SceneModel.ChildArchive) -> Void

    func body(content: Content) -> some View {
        let presented = Binding(
            get: { Self.isPresenting(kind, in: scene) },
            set: { if !$0, Self.isPresenting(kind, in: scene) { scene.childArchive = nil } }
        )
        let pending = scene.childArchive.flatMap { $0.prompt.kind == kind ? $0 : nil }
        content.alert(Text(Self.title(of: kind, in: scene)), isPresented: presented, presenting: pending) { pending in
            ForEach(pending.prompt.buttons, id: \.label) { button in
                Button(button.label, role: Self.role(button.role)) {
                    if let chosen = button.answer { answer(chosen, pending) }
                }
                .accessibilityIdentifier("archive-children-\(Self.idSuffix(button.answer))")
            }
        } message: { pending in
            Text(pending.prompt.message)
        }
    }

    static func isPresenting(_ kind: ChildArchivePrompt.Kind, in scene: SceneModel) -> Bool {
        scene.childArchive?.prompt.kind == kind
    }

    /// Outlives the dismissal (`childArchive` is nil or the next question first): the first question's last title
    /// (`unfinishedChildrenTitle`), the second's fixed one.
    static func title(of kind: ChildArchivePrompt.Kind, in scene: SceneModel) -> String {
        switch kind {
        case .unfinishedChildren: scene.unfinishedChildrenTitle
        case .childrenWouldLoseWork: ChildArchivePrompt(.childrenWouldLoseWork, parentName: "", children: []).title
        }
    }

    static func role(_ role: ChildArchivePrompt.Button.Role) -> ButtonRole? {
        switch role {
        case .plain: nil
        case .destructive: .destructive
        case .cancel: .cancel
        }
    }

    static func idSuffix(_ answer: ArchiveFlow.Answer?) -> String {
        switch answer {
        case .keepChildren: "keep"
        case .archiveChildren: "archive"
        case .discardChildrenWork: "discard"
        case nil: "cancel"
        // Not a children answer: never on this alert's buttons.
        case .stopWork: "stop-work"
        case .force: "force"
        case .removeFromQueue: "remove-from-queue"
        }
    }
}
