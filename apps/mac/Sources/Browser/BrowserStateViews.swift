import PercolatorClient
import PercolatorUI
import SwiftUI

/// A browser tab with nothing loaded (#255, mock 2 without the servers list, which is #257): this project's recent
/// pages on this host, newest first.
struct BrowserEmptyState: View {
    let entries: [BrowserRecents.Entry]
    let open: (URL) -> Void

    var body: some View {
        Group {
            if entries.isEmpty {
                ContentUnavailableView("New Tab", systemImage: "globe", description: Text("Enter an address or a search above."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Recent")
                            .font(.headline)
                            .padding(.bottom, Spacing.xs)
                        ForEach(Array(entries.enumerated()), id: \.element.url) { index, entry in
                            Button {
                                if let url = URL(string: entry.url) { open(url) }
                            } label: {
                                HStack(spacing: Spacing.m) {
                                    Image(systemName: "globe").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title ?? BrowserURL.hostAndPort(entry.url) ?? entry.url).lineLimit(1)
                                        Text(BrowserURL.display(entry.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("browser-recent-\(index)")
                        }
                    }
                    .padding(Spacing.xl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-empty")
    }
}

/// A failed load (#255, mock 3 without the session's servers, which is #257): what went wrong and Try Again.
struct BrowserFailureView: View {
    let failure: BrowserLoadFailure
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(failure.title, systemImage: "exclamationmark.triangle")
        } description: {
            if let detail = failure.detail { Text(detail) }
        } actions: {
            Button("Try Again", action: retry)
                .accessibilityIdentifier("browser-try-again")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-error")
    }
}
