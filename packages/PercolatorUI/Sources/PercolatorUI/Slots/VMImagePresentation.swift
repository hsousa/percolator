import Foundation
import PercolatorProtocol

/// What Settings shows about a host's UI-test VM (#1045, ADR 0029).
public struct VMImagePresentation: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case checking
        /// The images, Tart or the Xcode build couldn't be read.
        case unknown
        case tartMissing
        case noImage(build: String)
        case settingUp(step: String?, percent: Int?)
        case ready(name: String)
    }

    public struct Image: Identifiable, Equatable, Sendable {
        public let build: String
        public let name: String
        public let size: String
        public let isCurrent: Bool
        /// No installed Xcode has this build (only known with the host's Xcode list): nothing runs on it any more.
        public var isUnused = false
        public var id: String { build }
        public var title: String {
            isUnused
                ? String(localized: "Unused image (Xcode build \(build))", bundle: #bundle)
                : String(localized: "Image for Xcode \(build)", bundle: #bundle)
        }
        public var detail: String {
            if isUnused { return String(localized: "\(name), \(size). No installed Xcode uses it.", bundle: #bundle) }
            return isCurrent
                ? String(localized: "\(name), \(size), current Xcode", bundle: #bundle)
                : String(localized: "\(name), \(size)", bundle: #bundle)
        }
    }

    public static let installCommand = "brew install openai/tools/tart"
    public static let setUpWarning = String(
        localized: "Setting up downloads about 60 GB. The image takes about 85 GB of disk, and 150 GB must be free to start.",
        bundle: #bundle)

    /// One installed Xcode's image (#1067).
    public struct XcodeRow: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case missing
            case ready(name: String)
            case settingUp(step: String?, percent: Int?)
        }

        public enum Action: Equatable, Sendable {
            /// `vm image create --xcode <build>`.
            case setUp
            /// Again, with the source the person picked (`sourceRequest`).
            case retry
            case cancel
        }

        /// The Xcode's build: what a setup asks for.
        public let build: String
        public let title: String
        /// `xcode-select`'s choice.
        public let isDefault: Bool
        public let image: Image?
        public let state: State
        /// Nil while another Xcode's setup runs, and for a ready image.
        public let action: Action?
        /// Set after this Xcode's setup stopped at the registry pre-check.
        public let sourceRequest: SourceRequest?
        public var id: String { build }
    }

    /// What a failed pre-check offers: the registry's tags as a picker and a free-text source (#1067).
    public struct SourceRequest: Hashable, Sendable {
        public static let maxBytes = VMImageSetupParams.maxBytes

        /// The build the retry asks for.
        public let xcode: String
        public let repository: String
        public let tags: [String]
        /// Picked at first: the Xcode's own tag when listed; never another Xcode's (its guest check fails after the pull).
        public let suggestedTag: String?
        /// The tag this Xcode maps to, which the registry lacks; nil when none does.
        public let missingTag: String?

        public init(xcode: String, repository: String, tags: [String], suggestedTag: String?, missingTag: String?) {
            self.xcode = xcode
            self.repository = repository
            self.tags = tags
            self.suggestedTag = suggestedTag
            self.missingTag = missingTag
        }

        public init(_ needed: VMImageSourceNeeded) {
            self.init(
                xcode: needed.xcodeBuild, repository: needed.repository, tags: needed.tags,
                suggestedTag: needed.tags.contains { $0 == needed.tag } ? needed.tag : nil, missingTag: needed.tag)
        }

        /// The source a retry sends: typed text (trimmed) over the picked tag; nil when it can't be one (empty, an option,
        /// spaces, too long), as the daemon would refuse it.
        public func source(tag: String?, typed: String) -> String? {
            let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = text.isEmpty ? tag.map { "\(repository):\($0)" } : text
            guard let source, !source.hasPrefix("-"), source.utf8.count <= Self.maxBytes,
                  source.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) })
            else { return nil }
            return source
        }
    }

    public let status: Status
    /// The current Xcode's first, then newest build first.
    public let images: [Image]
    public let failure: String?
    public var offersSetUp: Bool {
        if case .noImage = status { true } else { false }
    }
    /// Newest Xcode first; empty without Tart, before the first read or without the host's Xcode list.
    public let xcodeRows: [XcodeRow]
    /// Images of no installed Xcode (all of them without the list).
    public let otherImages: [Image]
    /// A failed pre-check no row shows (no list, or an Xcode no longer listed): shown with the status.
    public let unclaimedSourceRequest: SourceRequest?
    /// The host's Xcode list is known: rows replace the single setup status.
    public let usesXcodeRows: Bool
    /// The single status line shows: no rows, or a setup no row claims (an Xcode no longer listed: its Cancel is there).
    public var showsStatus: Bool {
        guard usesXcodeRows, !xcodeRows.isEmpty else { return true }
        if case .settingUp = status { return !xcodeRows.contains { $0.action == .cancel } }
        return false
    }

    public init(state: VMImageState?, xcodes: [XcodeInstall]? = nil) {
        let state = state ?? VMImageState()
        failure = state.failure
        images = (state.images ?? []).map { image in
            Image(
                build: image.build, name: image.name, size: image.sizeBytes.formatted(.byteCount(style: .file)),
                isCurrent: image.build == state.currentBuild)
        }.sorted { left, right in
            left.isCurrent != right.isCurrent
                ? left.isCurrent : left.build.compare(right.build, options: .numeric) == .orderedDescending
        }
        if let setup = state.setup {
            status = .settingUp(step: setup.step, percent: setup.percent)
        } else if state.tart == false {
            status = .tartMissing
        } else if state.tart == true, state.images != nil, let build = state.currentBuild {
            status = images.first(where: \.isCurrent).map { .ready(name: $0.name) } ?? .noImage(build: build)
        } else {
            status = state.tart == nil && state.failure == nil ? .checking : .unknown
        }
        usesXcodeRows = xcodes != nil
        let installs = XcodePickerModel.distinct(xcodes ?? [])
        unclaimedSourceRequest = state.setup == nil
            ? state.sourceNeeded.flatMap { needed in
                state.tart == true && state.images != nil && installs.contains { $0.build == needed.xcodeBuild }
                    ? nil : SourceRequest(needed)
            }
            : nil
        let byBuild = Dictionary(images.map { ($0.build, $0) }) { first, _ in first }
        otherImages = images.filter { image in !installs.contains { $0.build == image.build } }.map { image in
            var image = image
            image.isUnused = xcodes != nil && !image.isCurrent
            return image
        }
        guard state.tart == true, state.images != nil else {
            xcodeRows = []
            return
        }
        // The Xcode it was asked for; none = the active one.
        let running = state.setup.flatMap { setup in
            setup.xcode.map { XcodePickerModel.install(matching: $0, in: installs)?.build } ?? state.currentBuild
        }
        xcodeRows = installs.map { install in
            let image = byBuild[install.build]
            let rowState: XcodeRow.State
            let action: XcodeRow.Action?
            var request: SourceRequest?
            if let setup = state.setup, running == install.build {
                rowState = .settingUp(step: setup.step, percent: setup.percent)
                action = .cancel
            } else {
                rowState = image.map { .ready(name: $0.name) } ?? .missing
                if state.setup == nil, let needed = state.sourceNeeded, needed.xcodeBuild == install.build {
                    request = SourceRequest(needed)
                }
                action = state.setup != nil ? nil : request != nil ? .retry : image != nil ? nil : .setUp
            }
            return XcodeRow(
                build: install.build, title: XcodePickerModel.title(install, in: installs), isDefault: install.selected,
                image: image, state: rowState, action: action, sourceRequest: request)
        }
    }
}

/// The one-time notice after a Mac UI run took the screen for lack of a VM (#1045).
public enum VMScreenRunNotice {
    public static func shows(_ state: VMImageState?, seen: Bool) -> Bool {
        guard !seen, let state, state.screenRunAt != nil else { return false }
        switch VMImagePresentation(state: state).status {
        case .tartMissing, .noImage: return true
        case .checking, .unknown, .settingUp, .ready: return false
        }
    }

    /// A screen run is known: read the images (once per run), since what is cached may be older than it.
    public static func needsRead(_ state: VMImageState?, seen: Bool) -> Bool {
        !seen && state?.screenRunAt != nil
    }
}
