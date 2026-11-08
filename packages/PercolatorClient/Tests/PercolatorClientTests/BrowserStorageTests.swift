import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct BrowserStorageTests {
    @Test func theDataStoreIDIsStablePerHostAndAWellFormedUUID() {
        let local = BrowserStoreIdentifier.uuid(for: .local)
        #expect(local == BrowserStoreIdentifier.uuid(for: .local))
        #expect(local != BrowserStoreIdentifier.uuid(for: .remote("h-0000abcd")))
        let bytes = local.uuid
        #expect(bytes.6 >> 4 == 5)
        #expect(bytes.8 >> 6 == 0b10)
    }

    /// Golden values: changing the id derivation orphans every user's persisted cookies and site data.
    @Test func theDataStoreIDsArePinned() {
        #expect(BrowserStoreIdentifier.uuid(for: .local) == UUID(uuidString: "837A86E1-F659-5464-853B-D480891D05E4"))
        #expect(BrowserStoreIdentifier.uuid(for: .remote("h-0000abcd")) == UUID(uuidString: "72D80FE1-7E8F-518C-8E26-777A73B923D1"))
    }

    @Test func theDataURLPrefixIsCaseInsensitive() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        #expect(BrowserFavicon.data(fromDataURL: "DATA:IMAGE/png;base64," + png.base64EncodedString()) == png)
    }

    @Test func anOversizedDataURLIsRejectedBeforeDecoding() {
        let huge = String(repeating: "A", count: BrowserFavicon.maxBytes * 2)
        #expect(BrowserFavicon.data(fromDataURL: "data:image/png;base64," + huge) == nil)
    }

    @Test func siteDataMatchesTheHostAndItsSubdomains() {
        #expect(BrowserSiteData.matches(recordName: "localhost", host: "localhost"))
        #expect(BrowserSiteData.matches(recordName: "example.com", host: "docs.example.com"))
        #expect(BrowserSiteData.matches(recordName: "Example.com", host: "example.COM"))
        #expect(!BrowserSiteData.matches(recordName: "example.com", host: "notexample.com"))
        #expect(!BrowserSiteData.matches(recordName: "", host: "example.com"))
    }

    @Test func aFaviconComesFromABase64ImageDataURLWithinTheLimit() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        #expect(BrowserFavicon.data(fromDataURL: "data:image/png;base64," + png.base64EncodedString()) == png)
        #expect(BrowserFavicon.data(fromDataURL: "data:text/html;base64," + png.base64EncodedString()) == nil)
        #expect(BrowserFavicon.data(fromDataURL: "data:image/svg+xml,<svg/>") == nil)
        #expect(BrowserFavicon.data(fromDataURL: "data:image/png;base64,") == nil)
        let big = Data(repeating: 1, count: BrowserFavicon.maxBytes + 1)
        #expect(BrowserFavicon.data(fromDataURL: "data:image/png;base64," + big.base64EncodedString()) == nil)
    }

    static func encoded(_ type: String) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func onlyRasterFaviconTypesAreDecoded() throws {
        for type in ["public.png", "public.jpeg", "com.compuserve.gif", "com.microsoft.ico"] {
            #expect(BrowserFavicon.isAllowedImage(try Self.encoded(type)), "\(type)")
        }
        #expect(!BrowserFavicon.isAllowedImage(try Self.encoded("public.tiff")))
        #expect(!BrowserFavicon.isAllowedImage(Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)))
        #expect(!BrowserFavicon.isAllowedImage(Data("%PDF-1.4\n%%EOF".utf8)))
        #expect(!BrowserFavicon.isAllowedImage(Data()))
        #expect(BrowserFavicon.allowedImageTypes == ["public.png", "com.microsoft.ico", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"])
    }

    @Test func aRefusedLoopbackLoadSaysNothingIsListening() {
        let failure = BrowserLoadFailure.make(url: "http://localhost:5174/docs", domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, description: "Could not connect")
        #expect(failure == BrowserLoadFailure(url: "http://localhost:5174/docs", title: "Nothing is listening on localhost:5174", detail: nil))
    }

    @Test func otherFailuresArePlainAndCancellationsAreNone() {
        let remote = BrowserLoadFailure.make(url: "https://example.com/", domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, description: "Could not connect")
        #expect(remote == BrowserLoadFailure(url: "https://example.com/", title: "Couldn't open this page", detail: "Could not connect"))
        #expect(BrowserLoadFailure.make(url: "https://example.com/", domain: NSURLErrorDomain, code: NSURLErrorCancelled, description: "") == nil)
        #expect(BrowserLoadFailure.make(url: "https://example.com/", domain: "WebKitErrorDomain", code: 102, description: "") == nil)
    }

    @Test func aRefusedForwardOfALoopbackURLSaysNothingIsListening() {
        let failure = BrowserLoadFailure.make(url: "http://localhost:3000/x", domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost, description: "lost", refused: true, onHost: "Studio")
        #expect(failure?.title == "Nothing is listening on localhost:3000")
        #expect(failure?.detail == "on Studio")
    }

    /// Edge: `refused` never turns a non-loopback failure or a cancelled load into the "nothing listening" page.
    @Test func refusedIsIgnoredForNonLoopbackAndCancelledLoads() {
        let outside = BrowserLoadFailure.make(url: "https://example.com/", domain: NSURLErrorDomain, code: NSURLErrorTimedOut, description: "slow", refused: true, onHost: "Studio")
        #expect(outside?.title == "Couldn't open this page")
        #expect(BrowserLoadFailure.make(url: "http://localhost:3000/", domain: NSURLErrorDomain, code: NSURLErrorCancelled, description: "", refused: true) == nil)
    }

    /// Edge: a dead local forward listener (WebKit: cannot connect to `localhost:<localPort>`) never blames the host.
    @Test func aStoppedForwardNeverSaysNothingIsListeningOnTheHost() {
        let failure = BrowserLoadFailure.make(
            url: "http://localhost:3000/", domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, description: "Could not connect",
            onHost: "Studio", forwardStopped: true
        )
        #expect(failure?.title == "Couldn't open this page")
        #expect(failure?.detail?.contains("Studio") == false)
        #expect(BrowserLoadFailure.make(url: "http://localhost:3000/", domain: NSURLErrorDomain, code: NSURLErrorCancelled, description: "", forwardStopped: true) == nil)
    }
}
