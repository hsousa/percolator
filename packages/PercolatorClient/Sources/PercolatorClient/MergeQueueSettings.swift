import Foundation
import PercolatorProtocol

extension LandingMethod {
    public var title: String {
        switch self {
        case .queue: String(localized: "Merge Queue")
        case .pullRequest: String(localized: "Pull Request")
        case .leave: String(localized: "Leave It to Me")
        }
    }
}

extension LandingMoment {
    public var title: String {
        switch self {
        case .asked: String(localized: "When I Ask")
        case .finished: String(localized: "When It’s Finished")
        }
    }
}

/// The project settings' Landing and Merge Queue rows (#1592, #1598, ADR 0061, 0065), git projects only: how and when work
/// lands, the trusted-only commands as written, what the person approved, and the writes the rows send (User scope).
public struct MergeQueueSettings: Equatable, Sendable {
    /// As written, also while their trust gate withholds them (`isWithheld`); empty when none.
    public let verify: String
    public let landed: String
    /// What the person approved; nil: nothing lands.
    public let consent: MergeQueueConsent?
    /// Whether the project folder follows the branch (#1605): the person's own, else the branch's, else the global one, else on.
    public let updatesProjectFolder: Bool
    /// What applies without the person's own.
    private let updatesWithoutUser: Bool
    /// How work lands; nil: the first landing asks.
    public let method: LandingMethod?
    private let methodWithoutUser: LandingMethod?
    public let moment: LandingMoment
    private let momentWithoutUser: LandingMoment
    /// What the branch shares is known: a pick of what applies without the person's own then needs none.
    private let isBranchKnown: Bool
    /// The project shares `finished`, which takes the person's own word: said while they haven't given any.
    public let suggestsFinished: Bool
    let settings: ProjectSettings?
    /// What the branch work lands on shares; nil: not known.
    let onBranch: MergeQueueCommands?

    public init(project: Project, queue: ProjectMergeQueue?) {
        settings = project.settings
        let settings = project.settings ?? ProjectSettings()
        verify = WorktreeSetupSettings.written(.mergeQueueVerify, in: settings)
        landed = WorktreeSetupSettings.written(.mergeQueueLanded, in: settings)
        consent = queue?.consent
        onBranch = queue?.shared
        let folder = settings[.mergeQueueUpdatesFolder]
        let shared = queue?.shared.map { $0.updatesProjectFolder } ?? folder.shared?.boolValue
        updatesWithoutUser = shared ?? folder.inherited?.boolValue ?? true
        updatesProjectFolder = (folder.userApplied ? folder.user?.boolValue : nil) ?? updatesWithoutUser

        func own(_ key: ProjectSettingKey) -> String? { settings[key].userApplied ? settings[key].user?.stringValue : nil }
        // The branch's once it is known, else the project folder's.
        let onBranch = queue?.shared
        let sharedMethod = onBranch.map(\.method) ?? settings[.landingMethod].shared?.stringValue
        methodWithoutUser = sharedMethod.flatMap(LandingMethod.init(setting:))
            ?? settings[.landingMethod].inherited?.stringValue.flatMap(LandingMethod.init(setting:))
        // An approved queue is an answer.
        method = own(.landingMethod).flatMap(LandingMethod.init(setting:)) ?? methodWithoutUser ?? (consent == nil ? nil : .queue)
        let sharedMoment = (onBranch.map(\.when) ?? settings[.landingWhen].shared?.stringValue).flatMap(LandingMoment.init(setting:))
        let inheritedMoment = settings[.landingWhen].inherited?.stringValue.flatMap(LandingMoment.init(setting:))
        isBranchKnown = onBranch != nil
        // A folder's `asked` may not be on the branch: a global `finished` isn't hidden behind it.
        momentWithoutUser = isBranchKnown && sharedMoment == .asked ? .asked : inheritedMoment ?? .asked
        let ownMoment = own(.landingWhen).flatMap(LandingMoment.init(setting:))
        moment = ownMoment ?? momentWithoutUser
        suggestsFinished = sharedMoment == .finished && ownMoment == nil && moment != .finished
    }

    /// The ways to pick from; nil, asking the first time, only where nothing else would apply.
    public var methods: [LandingMethod?] { (method == nil ? [nil] : []) + LandingMethod.allCases }

    /// The pickers' edits. Nil when nothing would change.
    public func methodWrite(_ value: LandingMethod?) -> SettingWrite? {
        guard let value, value != method else { return nil }
        return SettingWrite(key: .landingMethod, user: isBranchKnown && value == methodWithoutUser ? .remove : .set(.string(value.rawValue)))
    }

    public func momentWrite(_ value: LandingMoment) -> SettingWrite? {
        guard value != moment else { return nil }
        return SettingWrite(key: .landingWhen, user: isBranchKnown && value == momentWithoutUser ? .remove : .set(.string(value.rawValue)))
    }

    /// The person's own command waits for the project's commands to be trusted. One in a repository file never does: it
    /// waits for its branch (`branchDifference`).
    public func isWithheld(_ key: ProjectSettingKey) -> Bool {
        guard let settings, !settings.localFileTracked else { return false }
        return settings[key].user != nil && !settings[key].userApplied
    }

    /// The branch whose Shared value isn't the project folder's (ADR 0063): only the branch's is used.
    public struct BranchDifference: Equatable, Sendable {
        public let branch: String
        /// The branch's; nil: it shares none. Untrusted text.
        public let value: String?
        /// The folder has one, waiting to get there.
        public let isPending: Bool
    }

    /// Nil when they are the same, when it isn't known, and when the person's own command goes before both. Never for
    /// `landingWhen`, whose shared `finished` doesn't apply from anywhere (`suggestsFinished`).
    public func branchDifference(_ key: ProjectSettingKey) -> BranchDifference? {
        let entry = (settings ?? ProjectSettings())[key]
        guard key != .landingWhen, let consent, let onBranch, entry.user == nil || !entry.userApplied else { return nil }
        // A local file git tracks is the repository's too.
        let inFolder = settings?.localFileTracked == true ? entry.user ?? entry.shared : entry.shared
        func shown(_ text: String?) -> String? {
            switch key {
            case .landingMethod: text.flatMap(LandingMethod.init(setting:))?.title
            default: text?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let folder = shown(inFolder?.scopeDisplay) ?? ""
        let branch = switch key {
        case .mergeQueueLanded: onBranch.landed
        case .mergeQueueUpdatesFolder: onBranch.updatesProjectFolder.map { ProjectSettingValue.bool($0).scopeDisplay }
        case .landingMethod: shown(onBranch.method)
        default: onBranch.verify
        }
        guard folder != branch ?? "" else { return nil }
        return BranchDifference(branch: consent.destination.branch, value: branch, isPending: !folder.isEmpty)
    }

    /// The toggle's edit. Nil when nothing would change. Not `SettingWrite.edit`: that compares with the project folder's
    /// Shared value, which isn't the one that applies.
    public func updatesFolderWrite(_ isOn: Bool) -> SettingWrite? {
        guard isOn != updatesProjectFolder else { return nil }
        return SettingWrite(key: .mergeQueueUpdatesFolder, user: isOn == updatesWithoutUser ? .remove : .set(.bool(isOn)))
    }

    /// A field's commit, as `WorktreeSetupSettings.commandWrite`.
    public func commandWrite(_ text: String, baseline: String, key: ProjectSettingKey) -> SettingWrite? {
        WorktreeSetupSettings.commandWrite(text, baseline: baseline, current: key == .mergeQueueLanded ? landed : verify, key: key, in: settings)
    }
}
