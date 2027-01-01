import Foundation
import PercolatorClient

// percolator-issue-link (#1709, ADR 0076): a Chromium browser starts it for Percolator's extension and speaks native messaging
// over stdin and stdout. It answers only that extension, and only a browser it knows.
exit(await IssueLinkHelper.run())
