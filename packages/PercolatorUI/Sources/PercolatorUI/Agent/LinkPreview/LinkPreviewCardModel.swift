import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a clicked link's preview card says, from the cache's outcome (nil: still loading, which the card shows as a skeleton).
/// GitHub issue/PR: `owner/repo #n`, title, author · relative date. Repo/commit/generic: subtitle, title, detail.
/// No preview: the URL without its scheme, "No preview". Remote host: "via <name>" footer.
struct LinkPreviewCardModel: Equatable {
    enum Glyph: Equatable { case issueOpen, issueClosed, pullOpen, pullClosed, pullMerged, pullDraft, repo, commit, page }

    var glyph: Glyph
    var heading: String?
    var title: String
    var detail: String?
    var byline: String?
    var footer: String?

    /// Spoken state of an issue or pull request (the glyph is decorative); nil for other cards.
    var stateDescription: String? {
        switch glyph {
        case .issueOpen: String(localized: "Open issue", bundle: .module)
        case .issueClosed: String(localized: "Closed issue", bundle: .module)
        case .pullOpen: String(localized: "Open pull request", bundle: .module)
        case .pullClosed: String(localized: "Closed pull request", bundle: .module)
        case .pullMerged: String(localized: "Merged pull request", bundle: .module)
        case .pullDraft: String(localized: "Draft pull request", bundle: .module)
        case .repo, .commit, .page: nil
        }
    }

    static func make(
        _ outcome: LinkPreviewCache.Outcome?, url: URL, hostName: String?, now: Date, locale: Locale
    ) -> LinkPreviewCardModel {
        let footer = hostName.map { String(localized: "via \($0)", bundle: .module) }
        switch outcome {
        case nil:
            let path = url.path(percentEncoded: false)
            return LinkPreviewCardModel(glyph: .page, title: (url.host(percentEncoded: false) ?? "") + (path == "/" ? "" : path))
        case .unavailable:
            return LinkPreviewCardModel(glyph: .page, title: withoutScheme(url), detail: String(localized: "No preview", bundle: .module), footer: footer)
        case .preview(let preview):
            let byline = byline(preview, now: now, locale: locale)
            switch preview.kind {
            case .githubIssue, .githubPullRequest:
                let heading = [preview.subtitle, preview.number.map { "#\($0)" }].compactMap(\.self).joined(separator: " ")
                return LinkPreviewCardModel(
                    glyph: glyph(preview), heading: heading.isEmpty ? nil : heading, title: preview.title, byline: byline,
                    footer: footer
                )
            case .githubRepo:
                return LinkPreviewCardModel(glyph: .repo, title: preview.title, detail: preview.detail, byline: byline, footer: footer)
            case .githubCommit, .generic:
                return LinkPreviewCardModel(
                    glyph: preview.kind == .githubCommit ? .commit : .page, heading: preview.subtitle, title: preview.title,
                    detail: preview.detail, byline: byline, footer: footer
                )
            }
        }
    }

    private static func glyph(_ preview: LinkPreview) -> Glyph {
        if preview.kind == .githubIssue { return preview.state == .closed ? .issueClosed : .issueOpen }
        switch preview.state {
        case .closed: return .pullClosed
        case .merged: return .pullMerged
        case .draft: return .pullDraft
        case .open, nil: return .pullOpen
        }
    }

    /// "octo · 3 days ago"; either part alone when the other is missing; nil when both are.
    private static func byline(_ preview: LinkPreview, now: Date, locale: Locale) -> String? {
        let author = preview.author.flatMap { $0.isEmpty ? nil : $0 }
        let date = preview.date.map { date in
            Date.AnchoredRelativeFormatStyle(anchor: date, presentation: .named, locale: locale).format(now)
        }
        let parts = [author, date].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func withoutScheme(_ url: URL) -> String {
        var text = url.absoluteString
        if let scheme = url.scheme, text.hasPrefix(scheme + "://") { text.removeFirst(scheme.count + 3) }
        if text.hasSuffix("/") && !text.dropLast().contains("/") { text.removeLast() }
        return text
    }
}
