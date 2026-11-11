#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import Foundation
import ImageIO
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Wording, symbols and which view shows what in the Files tab (#226). Pure, so they are tested.
public enum FilePresentation {
    public static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    public static func binaryText(size: Int64) -> String {
        String(localized: "Binary file · \(sizeText(size))", bundle: #bundle)
    }

    /// A preview the daemon refused. The timeout's sentence (`internalError`) and other messages read as sent.
    public static func failureText(code: ProtocolError.Code?, message: String) -> String {
        switch code {
        case .outsideWorkspace?: String(localized: "This link points outside the session's folder.", bundle: #bundle)
        case .permissionDenied?: String(localized: "Percolator isn't allowed to read this file.", bundle: #bundle)
        default: message
        }
    }

    /// Under the filter's results when the daemon found more than `count` (`FileSearchResult.maxPaths`).
    public static func resultsTruncatedText(count: Int = FileSearchResult.maxPaths) -> String {
        String(localized: "Showing the first \(count) matches.", bundle: #bundle)
    }

    /// The last row of a folder the daemon listed only the first `count` (`FileListing.maxEntries`) entries of.
    public static func listingTruncatedText(count: Int = FileListing.maxEntries) -> String {
        String(localized: "Showing the first \(count.formatted()) items.", bundle: #bundle)
    }

    /// The truncation note's accessibility id: `files-truncated-<folder>` (`files-truncated-` for the root).
    static func truncationNoteID(_ row: FileTreeModel.Row) -> String {
        "files-truncated-" + row.path.dropFirst(FileTreeModel.truncationNotePath("").count)
    }

    public static func markLabel(_ mark: FileTreeModel.Mark) -> String {
        switch mark {
        case .added: String(localized: "added", bundle: #bundle)
        case .modified: String(localized: "modified", bundle: #bundle)
        case .deleted: String(localized: "deleted", bundle: #bundle)
        }
    }

    /// A row's state in words (never colour alone): folder expansion, ignored, link, diff mark.
    public static func accessibilityValue(for row: FileTreeModel.Row) -> String {
        var parts: [String] = []
        if row.kind == .dir {
            parts.append(row.isExpanded ? String(localized: "expanded", bundle: #bundle) : String(localized: "collapsed", bundle: #bundle))
        }
        if row.ignored { parts.append(String(localized: "ignored", bundle: #bundle)) }
        if row.kind == .symlink { parts.append(String(localized: "link", bundle: #bundle)) }
        if let mark = row.mark { parts.append(markLabel(mark)) }
        return parts.joined(separator: ", ")
    }

    public static func symbol(for row: FileTreeModel.Row) -> String {
        switch row.kind {
        case .dir: row.isExpanded ? "folder.fill" : "folder"
        case .symlink: "arrow.up.right.square"
        case .file: "doc"
        }
    }

    /// How a row's name, icon and mark are tinted. Folder icons are accent (folders are never selected, so the
    /// selection fill never hides them; ignored ones secondary); other icons take the name's text colour (primary,
    /// secondary when ignored or deleted), so a selected file's icon stays visible; marks are coloured except on a
    /// selected row (increased background prominence), where they follow the text colour.
    enum RowTone: Equatable { case accent, primary, secondary, mark, onSelection }

    static func textTone(for row: FileTreeModel.Row) -> RowTone { row.ignored || row.isDeleted ? .secondary : .primary }

    static func iconTone(for row: FileTreeModel.Row) -> RowTone {
        row.kind == .dir && !row.ignored ? .accent : textTone(for: row)
    }

    static func markTone(prominent: Bool) -> RowTone { prominent ? .onSelection : .mark }

    static func markColor(_ mark: FileTreeModel.Mark) -> Color {
        switch mark {
        case .added: .diffAdded
        case .modified: .diffModified
        case .deleted: .diffRemoved
        }
    }

    // MARK: Preview

    /// A centred message in place of the file's content (`DiffUnavailable`).
    struct Placeholder: Equatable {
        let title: LocalizedStringKey
        let symbol: String
        let description: String?
        /// Its accessibility id.
        let id: String
        /// Offers Retry (reads the selection again).
        let retry: Bool
    }

    enum PreviewBody: Equatable {
        case loading
        case text(String, truncated: Bool)
        /// Drawn when the platform decodes it, else `undecodableImage`.
        case image(Data, size: Int64)
        case placeholder(Placeholder)
    }

    /// The preview's header: the workspace-relative path, and the size once content arrived.
    struct Header: Equatable {
        let path: String
        let size: String?
    }

    static func body(for preview: FileTreeModel.Preview) -> PreviewBody {
        switch preview {
        case .none:
            .placeholder(Placeholder(title: "Select a File", symbol: "doc.text", description: nil, id: "files-preview-empty", retry: false))
        case .loading:
            .loading
        case let .content(_, .text(text, truncated, _)):
            .text(text, truncated: truncated)
        case let .content(_, .image(data, _, size)):
            .image(data, size: size)
        // The Files tab reads whole files only: an oversized image or PDF (#474, chunked reads) shows as binary here.
        case let .content(_, .binary(size)), let .content(_, .oversized(_, size)):
            .placeholder(Placeholder(title: "No Preview", symbol: "doc.zipper", description: binaryText(size: size), id: "files-preview-binary", retry: false))
        case .removed:
            .placeholder(Placeholder(title: "File Removed", symbol: "doc.badge.ellipsis", description: nil, id: "files-preview-removed", retry: false))
        case .deleted:
            .placeholder(Placeholder(
                title: "Deleted in This Session", symbol: "trash",
                description: String(localized: "Open it in the diff to see what was removed.", bundle: #bundle), id: "files-preview-deleted", retry: false
            ))
        case .brokenLink:
            // Reading again could find the target once it exists.
            .placeholder(Placeholder(
                title: "Can't Show This File", symbol: "exclamationmark.triangle",
                description: String(localized: "This link's target doesn't exist.", bundle: #bundle), id: "files-preview-broken-link", retry: true
            ))
        case let .failed(_, code, message):
            // Reading again can't bring a link back inside the workspace.
            .placeholder(Placeholder(
                title: "Can't Show This File", symbol: "exclamationmark.triangle", description: failureText(code: code, message: message),
                id: "files-preview-error", retry: code != .outsideWorkspace
            ))
        }
    }

    static func header(for preview: FileTreeModel.Preview) -> Header? {
        switch preview {
        case .none: nil
        case .content(let path, let content): Header(path: path, size: sizeText(content.size))
        case .loading(let path), .removed(let path), .deleted(let path), .brokenLink(let path), .failed(let path, _, _): Header(path: path, size: nil)
        }
    }

    static func undecodableImage(size: Int64) -> Placeholder {
        Placeholder(title: "No Preview", symbol: "photo", description: binaryText(size: size), id: "files-preview-binary", retry: false)
    }

    /// The longest side, in pixels, an image preview is decoded at (a pane never needs more).
    static let maxImagePixels = 4096

    /// `data` decoded and downsampled to `maxPixels` on its longest side (ImageIO; SVG and PDF, which ImageIO doesn't draw,
    /// through the platform image); nil when the platform can't decode it. Slow: call off the main actor.
    nonisolated static func decodeImage(_ data: Data, maxPixels: Int = maxImagePixels) -> CGImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return image }
        }
        #if canImport(AppKit)
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return UIImage(data: data)?.cgImage
        #endif
    }

    // MARK: Sidebar

    /// What the left side shows: the tree (blank filter) or the filter's results.
    enum Sidebar: Equatable {
        /// `rootFailure`: the root's newest re-list failed; its old children still show.
        case tree([FileTreeModel.Row], rootFailure: String?)
        case treeLoading
        /// The root's first listing failed.
        case treeFailure(String)
        case treeEmpty
        case searching
        case results([String], truncated: Bool)
        case noMatches
        case searchError(String)
    }

    /// `rows` is asked only for the tree (flattening the listings is work a filter's results don't need).
    static func sidebar(
        filter: String, isSearching: Bool, results: FileSearchResult?, searchError: String?, rootFailure: String?, rootLoaded: Bool,
        rows: () -> [FileTreeModel.Row]
    ) -> Sidebar {
        guard filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if let searchError { return .searchError(searchError) }
            // Older results stay while the next answer is on its way, except "no matches" (it would flash).
            if let results, !results.paths.isEmpty { return .results(results.paths, truncated: results.truncated) }
            return isSearching || results == nil ? .searching : .noMatches
        }
        let rows = rows()
        if !rows.isEmpty { return .tree(rows, rootFailure: rootFailure) }
        if let rootFailure { return .treeFailure(rootFailure) }
        return rootLoaded ? .treeEmpty : .treeLoading
    }

    /// A filter result as its name and its folder (nil at the root).
    struct ResultParts: Equatable {
        let name: String
        let folder: String?
    }

    @MainActor static func resultParts(_ path: String) -> ResultParts {
        let folder = FilesSession.parent(of: path)
        return ResultParts(name: FilesSession.name(of: path), folder: folder.isEmpty ? nil : folder)
    }

    /// A filter result's spoken label: its name, then its folder (a List row's `.combine` reads as empty).
    @MainActor static func resultLabel(_ path: String) -> String {
        let parts = resultParts(path)
        guard let folder = parts.folder else { return parts.name }
        return String(localized: "\(parts.name), in \(folder)", bundle: #bundle)
    }

    /// The row expands/collapses (a click anywhere on it, the chevron's or the name's accessibility action) and is never
    /// selected: folders only. Files, links and ghost rows are selected; a truncation note is neither.
    static func isToggleable(_ row: FileTreeModel.Row) -> Bool { row.kind == .dir && !row.isTruncationNote }
}
