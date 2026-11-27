import Foundation
import Observation
import PercolatorProtocol

/// The Reclaim sheet (#805, ADR 0017): a `disk.reclaim` dry run listed with sizes and checkboxes (the automatic set
/// preselected; free worktrees, build output of idle held ones, simulator caches and VM images opt-in), then one run of the chosen
/// items. Works for any host's store.
@MainActor @Observable
public final class DiskReclaimModel: Identifiable {
    public enum Phase: Equatable, Sendable {
        case loading
        /// The dry run failed (`failure`).
        case failed
        /// The dry run found nothing with a size.
        case nothing
        /// Candidates listed; a refused run comes back here with `failure`.
        case ready
        case reclaiming
        /// `result` holds what the run did.
        case done
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public let item: DiskReclaimItem
        public let title: String
        public let detail: String
        public let bytes: Int64
        public var id: DiskReclaimItem { item }
        public var bytesText: String { DiskUsagePresentation.bytes(bytes) }
    }

    public nonisolated let id = UUID()
    public let projectID: ProjectID
    public private(set) var phase: Phase = .loading
    public private(set) var rows: [Row] = []
    public private(set) var selected: Set<DiskReclaimItem> = []
    public private(set) var failure: (any Error)?
    public private(set) var result: DiskReclaimResult?
    @ObservationIgnored private let store: DaemonStore
    /// Checkout titles by path (`DiskUsagePresentation.titles`), naming a held slot's build output.
    @ObservationIgnored private let titles: [String: String]
    @ObservationIgnored private let onReclaimed: @MainActor () -> Void
    /// A dry run is in flight: a second `load()` meanwhile sends nothing.
    @ObservationIgnored private var loadInFlight = false

    public init(
        projectID: ProjectID, store: DaemonStore, titles: [String: String], onReclaimed: @escaping @MainActor () -> Void
    ) {
        self.projectID = projectID
        self.store = store
        self.titles = titles
        self.onReclaimed = onReclaimed
    }

    /// The dry run (again after a failure). Rows with no size are left out.
    public func load() async {
        guard phase == .loading || phase == .failed, !loadInFlight else { return }
        loadInFlight = true
        defer { loadInFlight = false }
        phase = .loading
        do {
            let answer = try await store.reclaimDisk(projectID, dryRun: true)
            rows = answer.entries.filter { $0.outcome == .candidate && $0.bytes > 0 }.map(row)
                .sorted { lhs, rhs in
                    let left = lhs.item.kind == .automatic, right = rhs.item.kind == .automatic
                    if left != right { return left }
                    return lhs.bytes > rhs.bytes
                }
            selected = Set(rows.map(\.item).filter { $0.kind == .automatic })
            failure = nil
            phase = rows.isEmpty ? .nothing : .ready
        } catch {
            failure = error
            phase = .failed
        }
    }

    public func isSelected(_ item: DiskReclaimItem) -> Bool { selected.contains(item) }

    /// Fixed while a run is in flight or done.
    public func toggle(_ item: DiskReclaimItem) {
        guard phase == .ready, rows.contains(where: { $0.item == item }) else { return }
        if selected.contains(item) { selected.remove(item) } else { selected.insert(item) }
    }

    public var selectedBytes: Int64 { rows.filter { selected.contains($0.item) }.reduce(0) { $0 + $1.bytes } }
    public var totalText: String { String(localized: "Reclaim \(DiskUsagePresentation.bytes(selectedBytes))") }
    public var canReclaim: Bool { phase == .ready && !selected.isEmpty }

    /// Deletes the chosen items, in list order. One run at a time: the phase changes before the request goes.
    public func reclaim() async {
        guard canReclaim else { return }
        let items = rows.map(\.item).filter { selected.contains($0) }
        phase = .reclaiming
        failure = nil
        do {
            result = try await store.reclaimDisk(projectID, dryRun: false, items: items)
            phase = .done
            onReclaimed()
        } catch {
            failure = error
            phase = .ready
        }
    }

    public var doneText: String? { result.map(Self.doneText) }

    static func doneText(_ result: DiskReclaimResult) -> String {
        let freed = result.freedBytes > 0
            ? String(localized: "Freed \(DiskUsagePresentation.bytes(result.freedBytes)).")
            : String(localized: "Nothing was freed.")
        let skipped = result.entries.filter { $0.outcome == .skipped }
        guard !skipped.isEmpty else { return freed }
        let reasons = Set(skipped.map { $0.reason ?? "" })
        let reason = reasons.count == 1 ? reasons.first.flatMap { $0.isEmpty ? nil : $0 } : nil
        let count = skipped.count == 1
            ? String(localized: "1 item was skipped")
            : String(localized: "\(skipped.count) items were skipped")
        return "\(freed) \(count)\(reason.map { ": \($0)" } ?? "")."
    }

    private func row(_ entry: DiskReclaimEntry) -> Row {
        let item = entry.item
        let folder = item.path.map { ($0 as NSString).lastPathComponent } ?? ""
        let (title, detail): (String, String) = switch item.kind {
        case .automatic:
            (String(localized: "Disposable build output"),
             String(localized: "Old VM test results, what the disk.disposable rules delete, and private simulators unused for 14 days"))
        case .freeSlot:
            (String(localized: "Free worktree"), String(localized: "\(folder) and its build caches move to the trash"))
        case .slotBuildOutput:
            (String(localized: "Build output of \(item.path.flatMap { titles[$0] } ?? folder)"),
             String(localized: "\(folder): declared build output, VM test results and DerivedData; the next build starts cold"))
        case .vmImage:
            (DiskUsagePresentation.vmImageTitle(build: item.build ?? ""),
             String(localized: "Golden image of another Xcode, shared by every project on this host"))
        case .simulatorCaches:
            (String(localized: "Simulator caches"), String(localized: "Shut-down simulator \(item.udid ?? "")"))
        }
        return Row(item: item, title: title, detail: detail, bytes: entry.bytes)
    }
}
