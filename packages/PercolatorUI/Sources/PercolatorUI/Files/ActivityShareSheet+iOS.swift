#if os(iOS)
import Foundation
import SwiftUI
import UIKit

/// A file handed to the share sheet (`SharedFileExport`), as a sheet's item.
public struct SharedFile: Identifiable, Equatable, Sendable {
    public let url: URL
    public var id: URL { url }

    public init(url: URL) { self.url = url }
}

/// The system share sheet over one file (#479: iOS's Share in place of Save… and Open in Default App).
public struct ActivityShareSheet: UIViewControllerRepresentable {
    let file: SharedFile

    public init(file: SharedFile) { self.file = file }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
    }

    public func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
