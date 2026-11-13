import Foundation

/// The ask before a clicked link leaves Percolator for another app (#521, ADR 0007): non-web schemes, and a local file the
/// default-app gate let through. Shows where it really goes, percent-encoded (`shown`), never the link's visible text.
public struct LinkAskPrompt: Equatable, Sendable {
    public let title: String
    /// The URL or resolved path, every invisible, control or non-ASCII mark percent-encoded.
    public let destination: String
    /// Which app opens it.
    public let detail: String

    /// A non-web link; `app`: the app that claims its scheme (`LinkAsk.appName(toOpen:)`), nil when unknown.
    public static func link(_ url: URL, app: String?) -> LinkAskPrompt {
        LinkAskPrompt(
            title: String(localized: "Open this link?", bundle: #bundle),
            destination: shown(url.absoluteString),
            detail: app.map { String(localized: "It opens in \(shown($0)).", bundle: #bundle) }
                ?? String(localized: "It opens outside Percolator, in the app that handles this kind of link.", bundle: #bundle)
        )
    }

    /// A local file (already resolved and found a plain document).
    public static func file(_ url: URL, app: String?) -> LinkAskPrompt {
        LinkAskPrompt(
            title: String(localized: "Open this file?", bundle: #bundle),
            destination: shown(url.path(percentEncoded: false)),
            detail: app.map { String(localized: "It opens in \(shown($0)).", bundle: #bundle) }
                ?? String(localized: "It opens in its default app.", bundle: #bundle)
        )
    }

    /// The window's alert for a file link the gate refused (not a plain document, missing, or unresolvable).
    public static func refusedFile(_ url: URL) -> String {
        let name = shown(url.lastPathComponent)
        return String(
            localized: "“\(name)” wasn’t opened: only plain documents (text, PDFs, images and the like) open from a link.",
            bundle: #bundle)
    }

    /// Printable ASCII stays (existing `%` escapes too); everything else (bidi overrides, zero-width marks, controls,
    /// spaces, non-ASCII) is percent-encoded UTF-8.
    static func shown(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: printableASCII) ?? text
    }

    private static let printableASCII = CharacterSet(charactersIn: Unicode.Scalar(0x21)! ... Unicode.Scalar(0x7E)!)
}
