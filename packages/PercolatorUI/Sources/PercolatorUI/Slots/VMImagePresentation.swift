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
        public var id: String { build }
        public var title: String { String(localized: "Image for Xcode \(build)", bundle: #bundle) }
        public var detail: String {
            isCurrent
                ? String(localized: "\(name), \(size), current Xcode", bundle: #bundle)
                : String(localized: "\(name), \(size)", bundle: #bundle)
        }
    }

    public static let installCommand = "brew install openai/tools/tart"
    public static let setUpWarning = String(
        localized: "Setting up downloads about 60 GB. The image takes about 85 GB of disk, and 150 GB must be free to start.",
        bundle: #bundle)

    public let status: Status
    /// The current Xcode's first, then newest build first.
    public let images: [Image]
    public let failure: String?
    public var offersSetUp: Bool {
        if case .noImage = status { true } else { false }
    }

    public init(state: VMImageState?) {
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
