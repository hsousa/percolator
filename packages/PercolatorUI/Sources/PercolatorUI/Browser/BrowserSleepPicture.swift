import ImageIO
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The last view of a tab that was asleep (#1666), between its page and the viewer's overlay until the page has loaded.
/// `fits`: a remote viewer letterboxes the page; a local one fills the pane from the page's top left corner.
public struct BrowserSleepPicture: View {
    private struct Progress: Equatable {
        let tab: BrowserTabID
        let asleep: Bool
        let loading: Bool
        let pageShows: Bool
        let failed: Bool
    }

    private let progress: Progress
    private let fetch: @MainActor (BrowserTabID) async -> Data?
    private let fits: Bool
    @State private var cover = BrowserSleepCover()
    @State private var image: CGImage?

    public init(tabID: BrowserTabID, tab: BrowserTab?, store: DaemonStore, pageShows: Bool, failed: Bool, fits: Bool) {
        self.init(tabID: tabID, tab: tab, pageShows: pageShows, failed: failed, fits: fits) { try? await store.browserSleepPicture(of: $0) }
    }

    init(tabID: BrowserTabID, tab: BrowserTab?, pageShows: Bool, failed: Bool, fits: Bool,
         fetch: @escaping @MainActor (BrowserTabID) async -> Data?) {
        progress = Progress(tab: tabID, asleep: tab?.asleep == true, loading: tab?.loading == true, pageShows: pageShows, failed: failed)
        self.fetch = fetch
        self.fits = fits
    }

    public var body: some View {
        ZStack {
            if let image {
                Color.clear.overlay(alignment: fits ? .center : .topLeading) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: fits ? .fit : .fill)
                }
                .clipped()
                .accessibilityElement()
                .accessibilityLabel(Text("Last view of this page", bundle: #bundle))
                .accessibilityIdentifier("browser-sleep-picture")
            }
        }
        .allowsHitTesting(false)
        .onChange(of: progress, initial: true) { old, now in
            if old.tab != now.tab { cover.end() }
            cover.follow(asleep: now.asleep, loading: now.loading, pageShows: now.pageShows, failed: now.failed) { [fetch] in
                await fetch(now.tab)
            }
        }
        .onChange(of: cover.picture) { _, data in image = data.flatMap(Self.image) }
        .onDisappear { cover.end() }
    }

    static func image(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}
