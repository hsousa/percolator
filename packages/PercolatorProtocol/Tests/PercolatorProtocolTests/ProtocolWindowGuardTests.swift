import Foundation
import Testing
@testable import PercolatorProtocol

/// ADR 0036: across `ProtocolVersion.minimumPeer...current` the pinned wire surface only grows (no removed method, event,
/// envelope, error code, field or raw value; frozen layouts unchanged), and every request method added after the floor
/// has a `ProtocolFeature` entry so clients gate it. A removal inside the window needs a shim until the floor passes it.
enum ProtocolWindowGuard {
    /// "<table> <version>: <name>" for every name pinned at a window version and missing from the next one.
    static func removals(_ name: String, _ table: [Int: [String]], floor: Int, current: Int) -> [String] {
        stride(from: floor, to: current, by: 1).flatMap { version -> [String] in
            guard let old = table[version], let new = table[version + 1] else { return [] }
            return Set(old).subtracting(new).sorted().map { "\(name) \(version + 1): \($0)" }
        }
    }

    /// Per-type tables: a type, or a field of a type, pinned at a window version and missing from the next one.
    static func removals(_ name: String, _ table: [Int: [String: [String]]], floor: Int, current: Int) -> [String] {
        stride(from: floor, to: current, by: 1).flatMap { version -> [String] in
            guard let old = table[version], let new = table[version + 1] else { return [] }
            return old.keys.sorted().flatMap { type -> [String] in
                guard let fields = new[type] else { return ["\(name) \(version + 1): \(type)"] }
                return Set(old[type] ?? []).subtracting(fields).sorted().map { "\(name) \(version + 1): \(type).\($0)" }
            }
        }
    }

    /// Frozen layouts (bytes, encodings, lengths): any change inside the window.
    static func changes<Value: Equatable>(_ name: String, _ table: [Int: Value], floor: Int, current: Int) -> [String] {
        stride(from: floor, to: current, by: 1).compactMap { version in
            guard let old = table[version], let new = table[version + 1], old != new else { return nil }
            return "\(name) \(version + 1): changed"
        }
    }

    /// Request methods pinned at `current` but not at `floor` with no `ProtocolFeature` entry above the floor.
    static func ungatedMethods(_ requests: [Int: [String]], floor: Int, current: Int, features: [ProtocolFeature]) -> [String] {
        let added = Set(requests[current] ?? []).subtracting(requests[floor] ?? [])
        return added.sorted().filter { method in
            !features.contains { $0.method == method && $0.since > floor && $0.since <= current }
        }
    }

    /// Every finding over the pinned `WireSurfaceTests` tables for the window `floor...current`.
    static func findings(floor: Int, current: Int, features: [ProtocolFeature] = ProtocolFeature.all) -> [String] {
        typealias W = WireSurfaceTests
        let lists: [(String, [Int: [String]])] = [
            ("request", W.requestSurfaces), ("response", W.responseSurfaces), ("event", W.eventSurfaces),
            ("envelope", W.envelopeSurfaces), ("errorCode", W.errorCodeSurfaces), ("agentEvent", W.agentEventSurfaces),
            ("conversationItem", W.conversationItemSurfaces), ("clientKind", W.clientKindSurfaces),
            ("notificationKind", W.notificationKindSurfaces), ("agentField", W.agentFields),
            ("accountUsageField", W.accountUsageFieldSurfaces), ("modelUsageWindowField", W.modelUsageWindowFieldSurfaces),
        ]
        let maps: [(String, [Int: [String: [String]]])] = [
            ("messageField", W.messageFieldSurfaces), ("projectAndSnapshotField", W.projectAndSnapshotFields),
            ("promptFirstField", W.promptFirstFieldSurfaces), ("providerField", W.providerFieldSurfaces),
            ("simulatorRawValue", W.simulatorRawValueSurfaces), ("slotField", SlotsWireTests.slotFieldSurfaces),
            ("slotTimelineField", SlotTimelineWireTests.fieldSurfaces),
        ]
        return lists.flatMap { removals($0.0, $0.1, floor: floor, current: current) }
            + maps.flatMap { removals($0.0, $0.1, floor: floor, current: current) }
            + changes("dataHeaderLength", W.dataHeaderLengths, floor: floor, current: current)
            + changes("dataHeader", W.dataHeaderGolden, floor: floor, current: current)
            + changes("uploadFrame", W.uploadFrameGolden, floor: floor, current: current)
            + changes("existingBranch", W.existingBranchEncodings, floor: floor, current: current)
            + changes("date", W.dateEncodings, floor: floor, current: current)
            + changes("iconGolden", W.iconGoldenSurfaces, floor: floor, current: current)
            + ungatedMethods(W.requestSurfaces, floor: floor, current: current, features: features)
                .map { "request \($0): no ProtocolFeature entry" }
    }
}

@Suite(.timeLimit(.minutes(1))) struct ProtocolWindowGuardTests {
    @Test func theWindowOnlyAdds() {
        #expect(ProtocolWindowGuard.findings(floor: ProtocolVersion.minimumPeer, current: ProtocolVersion.current) == [])
    }

    @Test func theFloorNeverPassesCurrent() {
        #expect(ProtocolVersion.minimumPeer <= ProtocolVersion.current)
        #expect(ProtocolVersion.window == ProtocolWindow(current: ProtocolVersion.current, minimumPeer: ProtocolVersion.minimumPeer))
    }

    /// The last bump only added (so a floor one below `current` would pass): keeps the guard exercised on real tables
    /// while `minimumPeer == current`.
    @Test func theLastBumpOnlyAdded() {
        let previous = ProtocolVersion.current - 1
        let findings = ProtocolWindowGuard.findings(floor: previous, current: ProtocolVersion.current)
            .filter { !$0.hasSuffix("no ProtocolFeature entry") }
        #expect(findings == [])
    }

    @Test func aRemovedNameInsideTheWindowIsFound() {
        let table = [10: ["a", "b"], 11: ["a"], 12: ["a", "c"]]
        #expect(ProtocolWindowGuard.removals("request", table, floor: 10, current: 12) == ["request 11: b"])
        #expect(ProtocolWindowGuard.removals("request", table, floor: 11, current: 12) == [])
    }

    @Test func aRemovedTypeOrFieldInsideTheWindowIsFound() {
        let table: [Int: [String: [String]]] = [10: ["T": ["x", "y"], "U": ["z"]], 11: ["T": ["x"]]]
        #expect(ProtocolWindowGuard.removals("messageField", table, floor: 10, current: 11) == ["messageField 11: T.y", "messageField 11: U"])
    }

    @Test func aChangedFrozenLayoutInsideTheWindowIsFound() {
        #expect(ProtocolWindowGuard.changes("dataHeader", [10: [UInt8(1)], 11: [2]], floor: 10, current: 11) == ["dataHeader 11: changed"])
        #expect(ProtocolWindowGuard.changes("dataHeader", [10: [UInt8(1)], 11: [1]], floor: 10, current: 11) == [])
    }

    @Test func aRequestAddedAfterTheFloorNeedsAFeatureEntry() {
        let requests = [10: ["hello"], 11: ["hello", "new.thing"], 12: ["hello", "new.thing", "newer.thing"]]
        #expect(ProtocolWindowGuard.ungatedMethods(requests, floor: 10, current: 12, features: []) == ["new.thing", "newer.thing"])
        let gated = [ProtocolFeature(method: "new.thing", since: 11), ProtocolFeature(method: "newer.thing", since: 12)]
        #expect(ProtocolWindowGuard.ungatedMethods(requests, floor: 10, current: 12, features: gated) == [])
        // An entry at or below the floor gates nothing: the floor peer would be sent a method it lacks.
        let wrong = [ProtocolFeature(method: "new.thing", since: 10), ProtocolFeature(method: "newer.thing", since: 12)]
        #expect(ProtocolWindowGuard.ungatedMethods(requests, floor: 10, current: 12, features: wrong) == ["new.thing"])
    }

    @Test func everyFeatureEntryNamesAPinnedMethodInsideTheWindow() {
        let pinned = Set(WireSurfaceTests.requestSurfaces[ProtocolVersion.current] ?? [])
        for feature in ProtocolFeature.all {
            #expect(pinned.contains(feature.method), "\(feature.method)")
            #expect(feature.since > ProtocolVersion.minimumPeer && feature.since <= ProtocolVersion.current, "\(feature.method)")
        }
    }
}
