import Foundation

/// Where the iOS `+` menu takes attachments from (#1076).
enum ComposerAttachSource: CaseIterable {
    case photos, camera, files

    static func offered(hasCamera: Bool) -> [ComposerAttachSource] { allCases.filter { $0 != .camera || hasCamera } }

    var title: LocalizedStringResource {
        switch self {
        case .photos: LocalizedStringResource("Photos", bundle: #bundle)
        case .camera: LocalizedStringResource("Camera", bundle: #bundle)
        case .files: LocalizedStringResource("Files", bundle: #bundle)
        }
    }

    var symbol: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .camera: "camera"
        case .files: "folder"
        }
    }

    var id: String {
        switch self {
        case .photos: "composer-add-photos"
        case .camera: "composer-add-camera"
        case .files: "composer-add-files"
        }
    }
}
