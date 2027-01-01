#if os(macOS)
import Foundation

/// A browser the issue extension works in (#1709, ADR 0076). A new one: an entry here with its signer and the folder it reads
/// native messaging hosts from, both checked against the browser itself.
public struct ChromiumBrowser: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let bundleID: String
    /// Who signs it (Apple team).
    public let teamID: String
    /// Under `~/Library/Application Support`.
    let folder: String

    public static let all = [
        ChromiumBrowser(id: "helium", name: "Helium", bundleID: "net.imput.helium", teamID: "S4Q33XPHB4", folder: "net.imput.helium"),
        ChromiumBrowser(id: "chrome", name: "Google Chrome", bundleID: "com.google.Chrome", teamID: "EQHXZ8M8AV", folder: "Google/Chrome"),
        // Brave reads Chrome's folder on the Mac (brave-core `BraveMainDelegate::PreSandboxStartup`).
        ChromiumBrowser(id: "brave", name: "Brave", bundleID: "com.brave.Browser", teamID: "KL8N8XSYF4", folder: "Google/Chrome"),
        ChromiumBrowser(id: "edge", name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", teamID: "UBF8T346G9", folder: "Microsoft Edge"),
        ChromiumBrowser(id: "vivaldi", name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi", teamID: "4XF3XNRN6Y", folder: "Vivaldi"),
        ChromiumBrowser(id: "arc", name: "Arc", bundleID: "company.thebrowser.Browser", teamID: "S6N382Y83G", folder: "Arc/User Data"),
    ]

    /// What the browser's own code must satisfy.
    var requirement: String {
        "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }
}

/// The browsers reading one folder: they are turned on and off together.
public struct BrowserFolder: Hashable, Sendable, Identifiable {
    /// The folder, under `~/Library/Application Support`.
    public let id: String
    public let browsers: [ChromiumBrowser]

    public var name: String { browsers.map(\.name).formatted(.list(type: .and)) }

    /// `browsers` by folder, in their order.
    public static func grouping(_ browsers: [ChromiumBrowser]) -> [BrowserFolder] {
        var folders: [String] = []
        for browser in browsers where !folders.contains(browser.folder) { folders.append(browser.folder) }
        return folders.map { folder in BrowserFolder(id: folder, browsers: browsers.filter { $0.folder == folder }) }
    }
}

/// What tells this build's extension from the other's: Debug and Release share nothing.
public struct ExtensionFlavor: Equatable, Sendable {
    /// The native messaging host's name, also in `helpers/chromium-extension/background.js`.
    public let hostName: String
    /// Fixed by `key` in the extension's manifest.
    public let extensionID: String
    public let scheme: String

    public static let release = ExtensionFlavor(
        hostName: "com.butitworks.percolator.issues", extensionID: "obiokhikcladeplannobfjopkdhmnacn", scheme: "percolator")
    public static let debug = ExtensionFlavor(
        hostName: "com.butitworks.percolator.debug.issues", extensionID: "fombbmnpkmemjccpbaljcfcndbdkihld", scheme: "percolator-dev")

    public var origin: String { "chrome-extension://\(extensionID)/" }
}

/// The file that tells a browser where the helper is and which extension may start it. Written only when the person turns
/// the browser on; the app keeps which ones are (macOS may ask before one app looks into another's folder, so nothing here
/// looks into one that is off).
public struct BrowserRegistration: Sendable {
    let support: URL
    let helper: URL
    let flavor: ExtensionFlavor

    /// `support`: `~/Library/Application Support`.
    public init(support: URL, helper: URL, flavor: ExtensionFlavor) {
        self.support = support
        self.helper = helper
        self.flavor = flavor
    }

    private struct Manifest: Codable, Equatable {
        var name: String
        var description = "Percolator: shows an issue's session in its page"
        var path: String
        var type = "stdio"
        var allowedOrigins: [String]

        enum CodingKeys: String, CodingKey {
            case name, description, path, type
            case allowedOrigins = "allowed_origins"
        }
    }

    private var manifest: Manifest { Manifest(name: flavor.hostName, path: helper.path, allowedOrigins: [flavor.origin]) }

    func file(in folder: BrowserFolder) -> URL {
        support.appending(path: folder.id).appending(path: "NativeMessagingHosts/\(flavor.hostName).json")
    }

    func isOn(_ folder: BrowserFolder) -> Bool { FileManager.default.fileExists(atPath: file(in: folder).path) }

    public func turnOn(_ folder: BrowserFolder) throws {
        let file = file(in: folder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try PrivateFile.write(encoder.encode(manifest), to: file)
    }

    public func turnOff(_ folder: BrowserFolder) throws {
        do {
            try FileManager.default.removeItem(at: file(in: folder))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    /// Writes the files of `folders`, which are on, again where they don't point at this app (it moved) or are gone.
    public func repair(_ folders: [BrowserFolder]) {
        for folder in folders {
            let written = (try? Data(contentsOf: file(in: folder))).flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
            if written != manifest { try? turnOn(folder) }
        }
    }
}
#endif
