import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// What a client's scenes (iOS, #1141) report for person approvals, app-wide: the host each shows, whether it is active and
/// can present a sheet, and the request it presents. A request is presented by one ACTIVE scene at a time: a claim is
/// check-and-set, so two scenes choosing it in one pass never both present it; a scene that is no longer active holds
/// no claim over the others (its sheet stays, an answer in either closes both). `PersonApprovalNotices.visibleHosts`
/// reads `windows`.
@MainActor @Observable
public final class PersonApprovalScenes {
    private var reports: [UUID: PersonApprovalWindow] = [:]

    /// How long the window may present something else (a sheet dismissing) before the scene stops counting as able to
    /// present: past it, its host's requests are notified.
    public static let busyGrace: TimeInterval = 1

    public init() {}

    public var windows: [PersonApprovalWindow] { Array(reports.values) }

    /// A scene's report; `host` nil = gone or showing no host. Another host drops its claim.
    public func update(_ scene: UUID, host: HostRef?, active: Bool, eligible: Bool) {
        guard let host else {
            reports[scene] = nil
            return
        }
        let old = reports[scene]
        let report = PersonApprovalWindow(
            host: host, active: active, eligible: eligible, presenting: old?.host == host ? old?.presenting : nil)
        if old != report { reports[scene] = report }
    }

    /// Takes `id` for `scene` (nil releases): false when another active scene presents it, or the scene never reported.
    public func claim(_ id: String?, by scene: UUID) -> Bool {
        guard var report = reports[scene] else { return id == nil }
        if let id, presented(besides: scene).contains(id) { return false }
        if report.presenting != id {
            report.presenting = id
            reports[scene] = report
        }
        return true
    }

    public func presenting(_ scene: UUID) -> String? { reports[scene]?.presenting }

    /// The requests other ACTIVE scenes present.
    public func presented(besides scene: UUID) -> Set<String> {
        Set(reports.compactMap { $0.key == scene || !$0.value.active ? nil : $0.value.presenting })
    }

    /// Whether a site prompt in `scene` waits for a person approval (it wins, as on the Mac): one the scene presents, or
    /// would choose now (`PersonApprovalPresentation.choose`, the window's own look aside).
    public func blocksSitePrompt(
        scene: UUID, pending: [PersonApprovalRequest], active: Bool, eligible: Bool, unverified: Bool
    ) -> Bool {
        if presenting(scene) != nil { return true }
        return PersonApprovalPresentation.choose(
            pending: pending, current: nil, active: active, eligible: eligible, elsewhere: presented(besides: scene),
            unverified: unverified) != nil
    }

    /// The scene's report eligibility: nothing else is up, and the window hasn't presented something else for
    /// `busyGrace` (a child's popover or sheet: its requests are notified meanwhile).
    public static func eligible(_ eligible: Bool, busySince: Date?, now: Date) -> Bool {
        guard eligible else { return false }
        guard let busySince else { return true }
        return now.timeIntervalSince(busySince) < busyGrace
    }
}
