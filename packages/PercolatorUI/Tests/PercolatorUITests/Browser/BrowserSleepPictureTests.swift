import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1666: the last view of a sleeping tab.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSleepPictureTests {
    /// A red JPEG.
    static func picture(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        #expect(CGImageDestinationFinalize(writer))
        return data as Data
    }

    @Test func readsThePictureAndShowsNothingForAnythingElse() throws {
        let read = try #require(BrowserSleepPicture.image(try Self.picture(width: 4, height: 2)))
        #expect(read.width == 4 && read.height == 2)
        #expect(BrowserSleepPicture.image(Data([1, 2, 3])) == nil)
    }

    #if os(macOS)
    private static let id = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    private static func tab(asleep: Bool?, loading: Bool?) -> BrowserTab {
        var tab = BrowserTab(id: id, url: "https://a.test/")
        tab.asleep = asleep
        tab.loading = loading
        return tab
    }

    private static func isRed(_ view: NSView, x: Int, y: Int) -> Bool {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = bitmap.pixelsWide / Int(view.bounds.width)
        guard let color = bitmap.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.deviceRGB) else { return false }
        // Loose: the display's profile shifts the drawn colour.
        return color.alphaComponent > 0.9 && color.redComponent > color.greenComponent + 0.4
    }

    /// A 2:1 picture in a square pane: a local viewer fills it, a remote one letterboxes it as its video; gone once loaded.
    @Test(arguments: [false, true]) func coversThePageUntilItHasLoaded(fits: Bool) async throws {
        let data = try Self.picture(width: 200, height: 100)
        var asked: [BrowserTabID] = []
        func view(_ tab: BrowserTab, pageShows: Bool) -> some View {
            BrowserSleepPicture(tabID: Self.id, tab: tab, pageShows: pageShows, failed: false, fits: fits) { id in
                asked.append(id)
                return data
            }
            .frame(width: 100, height: 100)
        }
        let window = TestWindow(width: 100, height: 100, styleMask: [.borderless])
        defer { window.close() }
        let host = NSHostingView(rootView: view(Self.tab(asleep: true, loading: nil), pageShows: false))
        window.contentView = host
        while !Self.isRed(host, x: 50, y: 50), !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(Self.isRed(host, x: 50, y: 5) == !fits)
        host.rootView = view(Self.tab(asleep: nil, loading: true), pageShows: true)
        await runMainLoop(for: 0.05)
        #expect(Self.isRed(host, x: 50, y: 50), "still loading")
        host.rootView = view(Self.tab(asleep: nil, loading: false), pageShows: true)
        while Self.isRed(host, x: 50, y: 50), !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(!Self.isRed(host, x: 50, y: 50))
        #expect(asked == [Self.id])
    }
    #endif
}
