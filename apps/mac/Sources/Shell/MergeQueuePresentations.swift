import PercolatorClient
import PercolatorUI
import SwiftUI

/// Archiving a session with work in the merge queue (#1592): Archive When Landed, Remove from Queue and Archive, or Cancel,
/// as the window's alert. One modifier for the session's own work and one for its children's (`asksChildren`), so the second
/// question presents while the first still dismisses. Ids `archive-queued-<when-landed|remove|cancel>`.
struct QueuedArchiveAlert: ViewModifier {
    let asksChildren: Bool
    let scene: SceneModel
    let answer: (QueuedArchivePrompt.Choice, SceneModel.QueuedArchive) -> Void
    /// Outlives the dismissal, when `queuedArchive` is nil already.
    @State private var title = ""

    func body(content: Content) -> some View {
        let pending = Self.pending(asksChildren: asksChildren, in: scene)
        let presented = Binding(
            get: { Self.pending(asksChildren: asksChildren, in: scene) != nil },
            set: { if !$0, Self.pending(asksChildren: asksChildren, in: scene) != nil { scene.queuedArchive = nil } })
        content
            .alert(Text(verbatim: pending?.prompt.title ?? title), isPresented: presented, presenting: pending) { pending in
                ForEach(pending.prompt.buttons, id: \.label) { button in
                    Button(button.label, role: Self.role(button.choice)) {
                        // Before the answer is sent: it can't be given twice, and its refusal may ask again.
                        scene.queuedArchive = nil
                        answer(button.choice, pending)
                    }
                    .accessibilityIdentifier("archive-queued-\(Self.idSuffix(button.choice))")
                }
            } message: { pending in
                Text(verbatim: pending.prompt.message)
            }
            .onChange(of: pending?.prompt.title) { _, new in if let new { title = new } }
    }

    static func pending(asksChildren: Bool, in scene: SceneModel) -> SceneModel.QueuedArchive? {
        scene.queuedArchive.flatMap { $0.prompt.children.isEmpty != asksChildren ? $0 : nil }
    }

    static func role(_ choice: QueuedArchivePrompt.Choice) -> ButtonRole? {
        switch choice {
        case .whenLanded: nil
        case .removeAndArchive: .destructive
        case .cancel: .cancel
        }
    }

    static func idSuffix(_ choice: QueuedArchivePrompt.Choice) -> String {
        switch choice {
        case .whenLanded: "when-landed"
        case .removeAndArchive: "remove"
        case .cancel: "cancel"
        }
    }
}

/// A landing's details as the window's sheet (#1592, #1607).
struct MergeQueueLogSheet: View {
    let scene: SceneModel
    let openBuild: @MainActor (String) -> Void
    @State private var model: MergeQueueLogModel

    init(request: MergeQueueLogRequest, scene: SceneModel, store: DaemonStore, openBuild: @escaping @MainActor (String) -> Void) {
        self.scene = scene
        self.openBuild = openBuild
        _model = State(initialValue: MergeQueueLogModel(request: request, store: store))
    }

    var body: some View {
        VStack(spacing: Spacing.l) {
            MergeQueueLogView(model: model, openBuild: openBuild)
            HStack {
                Spacer()
                Button("Done") { scene.mergeQueueLog = nil }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("merge-queue-log-done")
            }
        }
        .padding(Spacing.xl)
        .frame(minWidth: 680, idealWidth: 840, minHeight: 400, idealHeight: 520)
        .task { await model.follow() }
    }
}
