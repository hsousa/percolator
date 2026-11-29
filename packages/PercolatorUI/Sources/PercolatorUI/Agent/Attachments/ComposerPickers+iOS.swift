#if os(iOS)
import PhotosUI
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The iOS composer's photo picker and camera (#1076), presented per agent (`ComposerModel`); what they return is loaded
/// through `attach`.
struct ComposerPickers: ViewModifier {
    let model: ComposerModel
    let attach: (@escaping @MainActor () async -> AttachmentItemProviders.Loaded) -> Void

    @State private var photos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: Binding(get: { model.pickingPhotos }, set: { [model] in model.pickingPhotos = $0 }),
                selection: $photos, maxSelectionCount: AttachmentLimits.maxPerPrompt, selectionBehavior: .ordered,
                matching: .images, preferredItemEncoding: .current)
            .onChange(of: photos) { _, picked in
                guard !picked.isEmpty else { return }
                photos = []
                attach { await Self.load(picked) }
            }
            .fullScreenCover(isPresented: Binding(get: { model.takingPhoto }, set: { [model] in model.takingPhoto = $0 })) {
                ComposerCamera { [model] jpeg in
                    model.takingPhoto = false
                    if let jpeg { attach { AttachmentItemProviders.Loaded(sources: [AttachmentItemProviders.photo(jpeg, type: .jpeg, index: 0)]) } }
                }
                .ignoresSafeArea()
            }
    }

    private static func load(_ items: [PhotosPickerItem]) async -> AttachmentItemProviders.Loaded {
        var loaded = AttachmentItemProviders.Loaded()
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                loaded.failed += 1
                continue
            }
            let type = item.supportedContentTypes.first { $0.conforms(to: .image) }
            loaded.sources.append(AttachmentItemProviders.photo(data, type: type, index: loaded.sources.count))
        }
        return loaded
    }
}

/// The system camera for one photo: its JPEG bytes, or nil when cancelled.
struct ComposerCamera: UIViewControllerRepresentable {
    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    let finished: (Data?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let finished: (Data?) -> Void

        init(finished: @escaping (Data?) -> Void) { self.finished = finished }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finished((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9))
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finished(nil) }
    }
}
#endif
