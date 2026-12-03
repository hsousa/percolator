import SwiftUI

/// A centred placeholder whose strings resolve in this package's bundle.
struct DiffUnavailable: View {
    let title: LocalizedStringKey
    let symbol: String
    var description: Text?

    var body: some View {
        ContentUnavailableView {
            Label { Text(title, bundle: .module) } icon: { Image(systemName: symbol) }
        } description: {
            description
        }
        // iOS sizes ContentUnavailableView to its content: under the scope bar the pair would float mid-tab.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
