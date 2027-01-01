import AppKit
import PercolatorClient
import PercolatorProtocol
import SafariServices

extension AppModel {
    /// The browsers' issue extension (#1709, ADR 0076). Under UI and hosted unit tests no real browser's folder is looked at or
    /// written: a folder in the test's home stands in for `~/Library/Application Support`, a browser is installed when its
    /// folder is there. `process`: this process's own options; a hosted test may pose as a normal launch.
    static func makeIssueExtensions(
        hosts: HostsStore, options: LaunchOptions, defaults: UserDefaults?, home: URL = PercolatorHome.root(), bundle: Bundle = .main,
        process: LaunchOptions = LaunchOptions()
    ) -> IssueExtensions {
        let isHosted = process.isUnitTesting && !options.isUITesting
        let options = isHosted ? process : options, defaults = isHosted ? nil : defaults
        let isTesting = options.isUITesting || options.isUnitTesting
        let root = registryFile(options: options, home: home).deletingLastPathComponent()
        let support = isTesting ? root.appending(path: "browsers") : URL.applicationSupportDirectory
        let folder = bundle.resourceURL?.appending(path: "browser-extension")
        let service = IssueLinkService(
            hosts: hosts, scheme: AppURLRoute.scheme, shippedVersion: folder.flatMap(IssueLinkService.version(ofExtensionAt:)), defaults: defaults)
        return IssueExtensions(
            service: service,
            registration: BrowserRegistration(
                support: support, helper: bundle.bundleURL.appending(path: "Contents/Helpers/\(IssueLinkHelper.name)"),
                flavor: AppURLRoute.scheme == ExtensionFlavor.debug.scheme ? .debug : .release),
            extensionFolder: folder, socket: IssueLinkHelper.socket(root: root),
            safari: isTesting ? .init(place: nil, isOn: { false }, openSettings: { nil }) : safari(in: bundle), defaults: defaults,
            isInstalled: { browser in
                guard isTesting else { return NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) != nil }
                return BrowserFolder.grouping([browser]).allSatisfy { FileManager.default.fileExists(atPath: support.appending(path: $0.id).path) }
            })
    }

    static let safariExtensionName = "PercolatorSafari.appex"

    /// The Safari extension in `bundle` (#1710, ADR 0077); without a place in a build not signed for the app group.
    private static func safari(in bundle: Bundle) -> IssueExtensions.Safari {
        let program = bundle.builtInPlugInsURL?.appending(path: safariExtensionName)
        let id = program.flatMap(Bundle.init(url:))?.bundleIdentifier ?? ""
        let place = id.isEmpty ? nil : SafariIssueLink.socket(bundle: bundle).flatMap { socket in
            program.map { SafariIssueLink.Place(socket: socket, program: $0) }
        }
        return IssueExtensions.Safari(
            place: place,
            isOn: {
                await withCheckedContinuation { continuation in
                    SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: id) { state, _ in continuation.resume(returning: state?.isEnabled) }
                }
            },
            openSettings: {
                await withCheckedContinuation { continuation in
                    SFSafariApplication.showPreferencesForExtension(withIdentifier: id) { continuation.resume(returning: $0?.localizedDescription) }
                }
            })
    }
}
