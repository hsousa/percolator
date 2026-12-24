import SwiftUI

/// A preview's centred message in place of the file (`FilePreviewPresentation.Placeholder`).
struct PreviewPlaceholderView: View {
    let placeholder: FilePreviewPresentation.Placeholder
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label { Text(placeholder.title, bundle: .module) } icon: { Image(systemName: placeholder.symbol) }
        } description: {
            if let description = placeholder.description { Text(verbatim: description) }
        } actions: {
            if placeholder.retry {
                Button(String(localized: "Retry", bundle: .module), action: retry).accessibilityIdentifier("preview-retry")
            }
        }
        .emptyStateFill()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(placeholder.id)
    }
}
