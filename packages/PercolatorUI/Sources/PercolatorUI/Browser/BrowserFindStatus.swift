import Foundation
import PercolatorProtocol

/// What a page's find bar says about its matches.
public enum BrowserFindStatus {
    /// Nil: nothing asked, or no answer yet.
    public static func text(_ found: BrowserFound?) -> String? {
        guard let found else { return nil }
        guard found.count > 0 else { return String(localized: "Not found", bundle: #bundle) }
        return String(localized: "\(found.active) of \(found.count)", bundle: #bundle)
    }

    /// Next and Previous have somewhere to go (an unanswered search may).
    public static func canStep(text: String, _ found: BrowserFound?) -> Bool { !text.isEmpty && found?.count != 0 }
}
