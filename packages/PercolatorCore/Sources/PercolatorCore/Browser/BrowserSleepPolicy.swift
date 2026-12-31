import Foundation
import PercolatorProtocol

/// When a hidden browser tab may sleep (#1666, ADR 0070). One set of rules; a reason only sets how long a tab must have
/// been hidden, and whether localhost pages count.
enum BrowserSleepPolicy {
    /// Loaded tabs kept without a reason to go lower; a new one past it puts the least recently viewed to sleep.
    static let loadedTabs = 8
    /// Automatic (#1675): the GB (2^30) the browser's page processes may use together before hidden tabs sleep.
    static func automaticMemoryLimitGB(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        min(max(Int(physicalMemory >> 30) / 8, 2), 8)
    }

    /// `browser.memoryLimitGB` in bytes: nil configured = Automatic; a nil answer = no limit.
    static func memoryBudget(limitGB: Int?, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> UInt64? {
        let limit = limitGB ?? automaticMemoryLimitGB(physicalMemory: physicalMemory)
        return limit > 0 ? UInt64(limit) << 30 : nil
    }

    /// How long a tab an agent used stays the agent's.
    static let agentHold: Duration = .seconds(30 * 60)
    static let interval: Duration = .seconds(60)
    /// How long a tab is hidden before its page stops drawing (#1667).
    static let backgroundAfter: Duration = .seconds(60)
    /// How long an agent's call waits for a page it woke.
    static let wakeLimit: Duration = .seconds(10)
    static let maxPictures = 24
    static let maxPictureBytes = 2 << 20

    enum Reason: CaseIterable {
        case pressure, idle, tabs, memory

        var minimumHidden: Duration {
            switch self {
            // Never the tab just left: switching between two tabs keeps both.
            case .tabs: .seconds(5)
            case .pressure: .seconds(60)
            case .memory: .seconds(5 * 60)
            case .idle: .seconds(24 * 3600)
            }
        }
    }

    struct Candidate: Equatable {
        var id: BrowserTabID
        var hiddenFor: Duration
        /// A page of this Mac (a dev server): its state is the person's work in progress.
        var isLocal: Bool
    }

    static func maySleep(_ candidate: Candidate, for reason: Reason) -> Bool {
        candidate.hiddenFor >= reason.minimumHidden && (!candidate.isLocal || reason == .pressure)
    }

    /// Least recently viewed first.
    static func order(_ candidates: [Candidate], for reason: Reason) -> [BrowserTabID] {
        candidates.filter { maySleep($0, for: reason) }
            .sorted { ($1.hiddenFor, $0.id.local) < ($0.hiddenFor, $1.id.local) }
            .map(\.id)
    }

    static func isLocalPage(_ url: String) -> Bool {
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
        if PrivateHost.key(forHost: host) == "localhost" || host.hasSuffix(".localhost") || host == "0.0.0.0" { return true }
        var address = in_addr()
        return inet_pton(AF_INET, host, &address) == 1 && UInt32(bigEndian: address.s_addr) >> 24 == 127
    }
}
