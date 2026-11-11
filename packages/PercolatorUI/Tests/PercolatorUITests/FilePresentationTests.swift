import CoreGraphics
import Foundation
import ImageIO
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct FilePresentationTests {
    static func row(
        kind: FileEntry.Kind = .file, expanded: Bool = false, ignored: Bool = false, mark: FileTreeModel.Mark? = nil, deleted: Bool = false
    ) -> FileTreeModel.Row {
        FileTreeModel.Row(
            path: "a", name: "a", depth: 0, kind: kind, size: nil, ignored: ignored, isExpanded: expanded, isLoading: false, failure: nil,
            mark: mark, isDeleted: deleted
        )
    }

    @Test func rowValuesSpellStateWithoutColour() {
        #expect(FilePresentation.accessibilityValue(for: Self.row(kind: .dir, ignored: true)) == "collapsed, ignored")
        #expect(FilePresentation.accessibilityValue(for: Self.row(kind: .dir, expanded: true)) == "expanded")
        #expect(FilePresentation.accessibilityValue(for: Self.row(mark: .modified)) == "modified")
        #expect(FilePresentation.accessibilityValue(for: Self.row(mark: .added)) == "added")
        #expect(FilePresentation.accessibilityValue(for: Self.row(mark: .deleted, deleted: true)) == "deleted")
        #expect(FilePresentation.accessibilityValue(for: Self.row(kind: .symlink)) == "link")
        #expect(FilePresentation.accessibilityValue(for: Self.row(ignored: true, mark: .added)) == "ignored, added")
        #expect(FilePresentation.accessibilityValue(for: Self.row()) == "")
    }

    @Test func symbolsFollowKindAndExpansion() {
        #expect(FilePresentation.symbol(for: Self.row(kind: .dir)) == "folder")
        #expect(FilePresentation.symbol(for: Self.row(kind: .dir, expanded: true)) == "folder.fill")
        #expect(FilePresentation.symbol(for: Self.row(kind: .symlink)) == "arrow.up.right.square")
        #expect(FilePresentation.symbol(for: Self.row()) == "doc")
    }

    @Test func iconsTakeTheTextColourAndASelectedRowsMarkFollowsIt() {
        #expect(FilePresentation.textTone(for: Self.row(kind: .dir)) == .primary)
        #expect(FilePresentation.textTone(for: Self.row()) == .primary)
        #expect(FilePresentation.textTone(for: Self.row(kind: .dir, ignored: true)) == .secondary)
        #expect(FilePresentation.textTone(for: Self.row(deleted: true)) == .secondary)
        #expect(FilePresentation.iconTone(for: Self.row(kind: .dir)) == .accent)
        #expect(FilePresentation.iconTone(for: Self.row(kind: .dir, ignored: true)) == .secondary)
        #expect(FilePresentation.iconTone(for: Self.row()) == .primary)
        #expect(FilePresentation.iconTone(for: Self.row(kind: .symlink)) == .primary)
        #expect(FilePresentation.iconTone(for: Self.row(deleted: true)) == .secondary)
        #expect(FilePresentation.markTone(prominent: false) == .mark)
        #expect(FilePresentation.markTone(prominent: true) == .onSelection)
    }

    @Test func marksAreLabelledInWords() {
        #expect(FilePresentation.markLabel(.added) == "added")
        #expect(FilePresentation.markLabel(.modified) == "modified")
        #expect(FilePresentation.markLabel(.deleted) == "deleted")
    }

    @Test func failuresAreWordedByCode() {
        #expect(FilePresentation.failureText(code: .outsideWorkspace, message: "x") == "This link points outside the session's folder.")
        #expect(FilePresentation.failureText(code: .permissionDenied, message: "x") == "Percolator isn't allowed to read this file.")
        #expect(FilePresentation.failureText(code: .internalError, message: "Reading the workspace took too long. Try again.")
            == "Reading the workspace took too long. Try again.")
        #expect(FilePresentation.failureText(code: nil, message: "offline") == "offline")
    }

    @Test func binaryTextNamesTheSize() {
        #expect(FilePresentation.binaryText(size: 2048).hasPrefix("Binary file · "))
        #expect(FilePresentation.binaryText(size: 2048).contains("KB"))
        #expect(FilePresentation.binaryText(size: 2048) == "Binary file · \(FilePresentation.sizeText(2048))")
        #expect(FilePresentation.sizeText(2048) == ByteCountFormatter.string(fromByteCount: 2048, countStyle: .file))
        #expect(!FilePresentation.sizeText(0).isEmpty)
    }

    // MARK: Preview

    @Test func noSelectionAsksForAFile() {
        let body = FilePresentation.body(for: .none)
        #expect(body == .placeholder(.init(title: "Select a File", symbol: "doc.text", description: nil, id: "files-preview-empty", retry: false)))
        #expect(FilePresentation.header(for: .none) == nil)
    }

    @Test func loadingShowsTheHeaderWithoutASize() {
        #expect(FilePresentation.body(for: .loading(path: "a/b.swift")) == .loading)
        #expect(FilePresentation.header(for: .loading(path: "a/b.swift")) == .init(path: "a/b.swift", size: nil))
    }

    @Test func textAndImagesShowTheirContent() {
        let text = FileTreeModel.Preview.content(path: "a.txt", .text("hi", truncated: true, size: 2))
        #expect(FilePresentation.body(for: text) == .text("hi", truncated: true))
        #expect(FilePresentation.header(for: text) == .init(path: "a.txt", size: FilePresentation.sizeText(2)))
        let image = FileTreeModel.Preview.content(path: "a.png", .image(Data([1, 2]), type: "image/png", size: 4096))
        #expect(FilePresentation.body(for: image) == .image(Data([1, 2]), size: 4096))
        #expect(FilePresentation.header(for: image) == .init(path: "a.png", size: FilePresentation.sizeText(4096)))
    }

    @Test func binaryNamesItsSize() {
        let preview = FileTreeModel.Preview.content(path: "a.bin", .binary(size: 2048))
        #expect(FilePresentation.body(for: preview) == .placeholder(.init(
            title: "No Preview", symbol: "doc.zipper", description: FilePresentation.binaryText(size: 2048), id: "files-preview-binary", retry: false
        )))
        #expect(FilePresentation.header(for: preview)?.size == FilePresentation.sizeText(2048))
    }

    /// The Files tab has no ranged reader (#474 added `oversized`; the preview tab, #476, reads them in chunks).
    @Test func anOversizedImageReadsAsBinaryWithItsSize() {
        let preview = FileTreeModel.Preview.content(path: "a.pdf", .oversized(type: "application/pdf", size: 9 << 20))
        #expect(FilePresentation.body(for: preview) == .placeholder(.init(
            title: "No Preview", symbol: "doc.zipper", description: FilePresentation.binaryText(size: 9 << 20), id: "files-preview-binary", retry: false
        )))
    }

    @Test func anImageThePlatformCantDecodeReadsAsBinary() {
        #expect(FilePresentation.undecodableImage(size: 10) == .init(
            title: "No Preview", symbol: "photo", description: FilePresentation.binaryText(size: 10), id: "files-preview-binary", retry: false
        ))
        #expect(FilePresentation.decodeImage(Data([0, 1, 2, 3])) == nil)
        #expect(FilePresentation.decodeImage(Data()) == nil)
    }

    /// A PNG of `width` × `height` pixels.
    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func imagesAreDecodedAndDownsampled() throws {
        let small = try #require(FilePresentation.decodeImage(try Self.png(width: 40, height: 20)))
        #expect(small.width == 40 && small.height == 20)
        let large = try #require(FilePresentation.decodeImage(try Self.png(width: 6000, height: 30)))
        #expect(large.width == FilePresentation.maxImagePixels)
    }

    @Test func removedAndDeletedFilesSaySo() {
        #expect(FilePresentation.body(for: .removed(path: "a")) == .placeholder(.init(
            title: "File Removed", symbol: "doc.badge.ellipsis", description: nil, id: "files-preview-removed", retry: false
        )))
        #expect(FilePresentation.header(for: .removed(path: "a")) == .init(path: "a", size: nil))
        #expect(FilePresentation.body(for: .deleted(path: "a")) == .placeholder(.init(
            title: "Deleted in This Session", symbol: "trash", description: "Open it in the diff to see what was removed.",
            id: "files-preview-deleted", retry: false
        )))
        #expect(FilePresentation.header(for: .deleted(path: "a")) == .init(path: "a", size: nil))
    }

    @Test func aBrokenLinkSaysItsTargetIsMissingAndOffersRetry() {
        #expect(FilePresentation.body(for: .brokenLink(path: "l")) == .placeholder(.init(
            title: "Can't Show This File", symbol: "exclamationmark.triangle", description: "This link's target doesn't exist.",
            id: "files-preview-broken-link", retry: true
        )))
        #expect(FilePresentation.header(for: .brokenLink(path: "l")) == .init(path: "l", size: nil))
    }

    @Test func truncationNotesNameTheirCapFromTheConstants() {
        #expect(FilePresentation.resultsTruncatedText() == "Showing the first 500 matches.")
        #expect(FilePresentation.resultsTruncatedText() == FilePresentation.resultsTruncatedText(count: FileSearchResult.maxPaths))
        #expect(FilePresentation.listingTruncatedText(count: 3) == "Showing the first 3 items.")
        #expect(FilePresentation.listingTruncatedText() == "Showing the first \(FileListing.maxEntries.formatted()) items.")
        #expect(FilePresentation.listingTruncatedText().contains("20"))
    }

    @Test func aTruncationNoteIsIdentifiedByItsFolder() {
        func note(_ dir: String) -> FileTreeModel.Row {
            FileTreeModel.Row(
                path: FileTreeModel.truncationNotePath(dir), name: "", depth: 0, kind: .file, size: nil, ignored: false, isExpanded: false,
                isLoading: false, failure: nil, mark: nil, isDeleted: false, isTruncationNote: true
            )
        }
        #expect(FilePresentation.truncationNoteID(note("Sources/App")) == "files-truncated-Sources/App")
        #expect(FilePresentation.truncationNoteID(note("")) == "files-truncated-")
    }

    @Test func failuresAreWordedAndRetriedUnlessOutsideTheWorkspace() {
        func failure(_ code: ProtocolError.Code?, _ message: String, retry: Bool) -> FilePresentation.PreviewBody {
            .placeholder(.init(
                title: "Can't Show This File", symbol: "exclamationmark.triangle", description: FilePresentation.failureText(code: code, message: message),
                id: "files-preview-error", retry: retry
            ))
        }
        #expect(FilePresentation.body(for: .failed(path: "a", code: .outsideWorkspace, message: "x")) == failure(.outsideWorkspace, "x", retry: false))
        #expect(FilePresentation.body(for: .failed(path: "a", code: .permissionDenied, message: "x")) == failure(.permissionDenied, "x", retry: true))
        #expect(FilePresentation.body(for: .failed(path: "a", code: .internalError, message: "slow")) == failure(.internalError, "slow", retry: true))
        #expect(FilePresentation.body(for: .failed(path: "a", code: nil, message: "offline")) == failure(nil, "offline", retry: true))
        #expect(FilePresentation.header(for: .failed(path: "a", code: nil, message: "x")) == .init(path: "a", size: nil))
    }

    // MARK: Sidebar

    static let rows = [row()]

    @Test func aBlankFilterShowsTheTree() {
        let sidebar = { (filter: String, rows: [FileTreeModel.Row], failure: String?, loaded: Bool) in
            FilePresentation.sidebar(filter: filter, isSearching: false, results: nil, searchError: nil, rootFailure: failure, rootLoaded: loaded) { rows }
        }
        #expect(sidebar("", Self.rows, nil, true) == .tree(Self.rows, rootFailure: nil))
        #expect(sidebar("  ", Self.rows, nil, true) == .tree(Self.rows, rootFailure: nil))
        // A failed re-list keeps the old children, with the failure above them.
        #expect(sidebar("", Self.rows, "gone", true) == .tree(Self.rows, rootFailure: "gone"))
        #expect(sidebar("", [], "gone", false) == .treeFailure("gone"))
        #expect(sidebar("", [], nil, false) == .treeLoading)
        #expect(sidebar("", [], nil, true) == .treeEmpty)
    }

    @Test func aFilterShowsItsResults() {
        let sidebar = { (searching: Bool, results: FileSearchResult?, error: String?) in
            FilePresentation.sidebar(filter: "ab", isSearching: searching, results: results, searchError: error, rootFailure: nil, rootLoaded: true) {
                // Flattening the tree is work the results never need.
                Issue.record("rows asked for while filtering")
                return Self.rows
            }
        }
        #expect(sidebar(true, nil, nil) == .searching)
        #expect(sidebar(false, nil, "broken") == .searchError("broken"))
        #expect(sidebar(false, FileSearchResult(paths: ["a/b", "c"], truncated: true), nil) == .results(["a/b", "c"], truncated: true))
        // Older results stay while the next answer is on its way.
        #expect(sidebar(true, FileSearchResult(paths: ["a/b"], truncated: false), nil) == .results(["a/b"], truncated: false))
        #expect(sidebar(false, FileSearchResult(paths: [], truncated: false), nil) == .noMatches)
        #expect(sidebar(true, FileSearchResult(paths: [], truncated: false), nil) == .searching)
        // A blank filter never shows results, whatever is left over.
        #expect(FilePresentation.sidebar(
            filter: " ", isSearching: false, results: FileSearchResult(paths: ["x"], truncated: false), searchError: "e", rootFailure: nil, rootLoaded: true
        ) { Self.rows } == .tree(Self.rows, rootFailure: nil))
    }

    @MainActor @Test func aResultShowsItsNameAndFolder() {
        #expect(FilePresentation.resultParts("packages/Core/a.swift") == .init(name: "a.swift", folder: "packages/Core"))
        #expect(FilePresentation.resultParts("README.md") == .init(name: "README.md", folder: nil))
        #expect(FilePresentation.resultLabel("packages/Core/a.swift") == "a.swift, in packages/Core")
        #expect(FilePresentation.resultLabel("README.md") == "README.md")
    }

    @Test func onlyFoldersToggleAndAreNeverSelected() {
        func row(_ kind: FileEntry.Kind, expanded: Bool = false, note: Bool = false) -> FileTreeModel.Row {
            FileTreeModel.Row(
                path: "p", name: "p", depth: 1, kind: kind, size: nil, ignored: false, isExpanded: expanded, isLoading: false, failure: nil,
                mark: nil, isDeleted: false, isTruncationNote: note
            )
        }
        #expect(FilePresentation.isToggleable(row(.dir)))
        #expect(FilePresentation.isToggleable(row(.dir, expanded: true)))
        #expect(!FilePresentation.isToggleable(row(.file)))
        #expect(!FilePresentation.isToggleable(row(.symlink)))
        #expect(!FilePresentation.isToggleable(row(.file, note: true)))
        #expect(!FilePresentation.isToggleable(Self.row()))
        // A diff-deleted ghost row is a file: selectable.
        #expect(!FilePresentation.isToggleable(Self.row(mark: .deleted, deleted: true)))
    }
}
