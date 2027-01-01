import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// Choosing where a cloned or new project goes (#1725).
@MainActor @Suite(.timeLimit(.minutes(1))) struct LocationPickerModelTests {
    /// `/h` holds `Code`, and `Documents`, which macOS guards; `/h/Code` holds `full` and an unreadable `locked`. `full` has a folder called `app`.
    final class Host: Sendable {
        let checks = Mutex<[String]>([])
        let parkBrowse = Mutex(false)
        let parked = Mutex<CheckedContinuation<Void, Never>?>(nil)
        let refusal = Mutex<ProtocolError?>(nil)
        /// What `/h/Code` fails with, as the daemon's starting folder.
        let failure = Mutex<ProtocolError?>(nil)
        let parkCheck = Mutex(false)
        let parkedCheck = Mutex<CheckedContinuation<Void, Never>?>(nil)

        func browse(_ path: String?) async throws -> HostDirectory {
            if parkBrowse.withLock({ $0 }) { await withCheckedContinuation { continuation in parked.withLock { $0 = continuation } } }
            try Task.checkCancellation()
            if path == nil, let failure = failure.withLock({ $0 }) { throw failure }
            switch path ?? "/h/Code" {
            case "/h": return Self.directory("/h", ["Code", "Documents"])
            case "/h/Code": return Self.directory("/h/Code", ["full", "locked"])
            case "/h/Code/full": return Self.directory("/h/Code/full", ["app"])
            default: throw ProtocolError(code: .notFound, message: "No such folder")
            }
        }

        private static func directory(_ path: String, _ names: [String]) -> HostDirectory {
            HostDirectory(
                path: path, home: "/h", parent: (path as NSString).deletingLastPathComponent,
                entries: names.map { HostEntry(name: $0, unreadable: $0 == "locked") }, places: ["/h"], projectFolders: [])
        }

        func check(_ parent: String, _ name: String?, _ opened: String?) async throws -> HostDestination {
            checks.withLock { $0.append(parent) }
            if parkCheck.withLock({ $0 }) { await withCheckedContinuation { continuation in parkedCheck.withLock { $0 = continuation } } }
            if let refusal = refusal.withLock({ $0 }) { throw refusal }
            let resolved = parent.hasPrefix("~") ? "/h" + parent.dropFirst() : parent
            let path = name.map { resolved + "/" + $0 } ?? resolved
            if resolved == "/h/Documents", opened != resolved {
                return HostDestination(path: path, parent: resolved, home: "/h", state: .unchecked)
            }
            return HostDestination(
                path: path, parent: resolved, home: "/h", state: resolved == "/h/Code/full" ? .notEmpty : .newFolder,
                createsParent: resolved.contains("New"))
        }
    }

    private let host = Host()
    private let clock = ManualClock()

    private func picker(location: String? = "/h/Code", name: String? = "app") -> LocationPickerModel {
        let host = host
        return LocationPickerModel(
            location: location, name: name, hostName: "Studio", isLocal: false, browse: { try await host.browse($0) },
            check: { try await host.check($0, $1, $2) }, clock: clock)
    }

    /// Lets the pause after a change pass.
    private func settle(_ picker: LocationPickerModel) async {
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(200))
        _ = await waitFor { picker.destination != nil || picker.error != nil }
    }

    @Test func itOpensAtTheFormsLocationAndShowsWhereTheProjectGoes() async {
        let picker = picker()
        await picker.start()
        #expect(picker.pathText == "~/Code")
        #expect(!picker.canChoose, "not before the daemon answered")
        await settle(picker)
        #expect(picker.canChoose)
        #expect(picker.resultPath == "~/Code/app")
    }

    @Test func choosingHandsOverTheParentAndASelectedFolderIsOne() async {
        let picker = picker(location: "/h")
        var chosen: [String] = []
        picker.onChosen = { chosen.append($0) }
        await picker.start()
        picker.browser.selection = "Code"
        #expect(picker.pathText == "~/Code")
        #expect(await picker.choose(), "asks at once rather than waiting for the pause")
        #expect(chosen == ["/h/Code"])
    }

    @Test func aTakenDestinationIsRefusedWithTheDaemonsReason() async {
        let picker = picker()
        picker.onChosen = { _ in Issue.record("chosen") }
        await picker.start()
        picker.browser.selection = "full"
        await settle(picker)
        #expect(picker.destination?.state == .notEmpty)
        #expect(!picker.canChoose)
        #expect(await !picker.choose())
        picker.browser.selection = "locked"
        #expect(picker.destination == nil && picker.pathText.isEmpty)
        #expect(await !picker.choose())
    }

    @Test func aTypedPathThatDoesntExistCanBeChosen() async {
        let picker = picker()
        var chosen: [String] = []
        picker.onChosen = { chosen.append($0) }
        await picker.start()
        picker.pathText = " ~/New/place "
        await settle(picker)
        #expect(picker.destination?.createsParent == true)
        #expect(await picker.choose())
        #expect(chosen == ["/h/New/place"])
        #expect(picker.browser.directory?.path == "/h/Code", "typing doesn't move the browser")
        // Moving in the browser takes over again.
        await picker.browser.open("/h")
        #expect(picker.pathText == "~")
    }

    @Test func typingAsksOnceItSettlesAndOnlyForTheLastPath() async {
        let picker = picker()
        await picker.start()
        await settle(picker)
        for text in ["/a", "/ab", "/abc"] { picker.pathText = text }
        #expect(picker.destination == nil, "the last answer isn't shown for another path")
        await settle(picker)
        #expect(host.checks.withLock { $0 } == ["/h/Code", "/abc"])
        picker.pathText = "  "
        #expect(await !picker.choose())
    }

    @Test func aLocationThatDoesntExistYetStaysInTheField() async {
        let picker = picker(location: "/h/New")
        await picker.start()
        #expect(picker.browser.directory?.path == "/h/Code" && picker.browser.error == nil)
        #expect(picker.pathText == "~/New")
        #expect(await picker.choose())
    }

    @Test func aFolderStillLoadingDoesntTakeATypedPathAway() async {
        host.parkBrowse.withLock { $0 = true }
        let picker = picker()
        let start = Task { await picker.start() }
        #expect(await waitFor { host.parked.withLock { $0 != nil } })
        picker.pathText = "~/New"
        host.parked.withLock { $0 }?.resume()
        await start.value
        #expect(picker.pathText == "~/New")
        await settle(picker)
        #expect(picker.resultPath == "~/New/app")
    }

    @Test func aPathTypedWhileAMissingLocationFallsBackStays() async {
        host.parkBrowse.withLock { $0 = true }
        let picker = picker(location: "/h/New")
        let start = Task { await picker.start() }
        #expect(await waitFor { host.parked.withLock { $0 != nil } })
        picker.pathText = "~/Work"
        host.parkBrowse.withLock { $0 = false }
        host.parked.withLock { $0 }?.resume()
        await start.value
        #expect(picker.browser.directory?.path == "/h/Code")
        #expect(picker.pathText == "~/Work")
    }

    /// Shortened with an unknown home it would read `~/h/New`, another folder.
    @Test func aMissingLocationIsShownWholeWhenTheHomeIsUnknown() async {
        host.failure.withLock { $0 = ProtocolError(code: .permissionDenied, message: "denied") }
        let picker = picker(location: "/h/New")
        await picker.start()
        #expect(picker.browser.directory == nil)
        #expect(picker.pathText == "/h/New")
    }

    @Test func choosingDoesntLoseItsAnswerToThePauseEnding() async {
        let picker = picker()
        await picker.start()
        picker.pathText = "~/New"
        await clock.waitForSleepers()
        host.parkCheck.withLock { $0 = true }
        let choice = Task { await picker.choose() }
        #expect(await waitFor { host.parkedCheck.withLock { $0 != nil } })
        host.parkCheck.withLock { $0 = false }
        clock.advance(by: .milliseconds(200))
        host.parkedCheck.withLock { $0 }?.resume()
        #expect(await choice.value)
        #expect(host.checks.withLock { $0 } == ["~/New"])
    }

    @Test func theFolderBeforeIsntChosenWhileAnotherOpens() async {
        let picker = picker()
        picker.onChosen = { _ in Issue.record("chosen") }
        await picker.start()
        await settle(picker)
        host.parkBrowse.withLock { $0 = true }
        let opening = Task { await picker.browser.open("/h") }
        #expect(await waitFor { host.parked.withLock { $0 != nil } })
        #expect(picker.destination?.isAvailable == true && !picker.canChoose)
        #expect(await !picker.choose())
        host.parked.withLock { $0 }?.resume()
        await opening.value
        await settle(picker)
        #expect(picker.canChoose)
    }

    @Test func aGuardedFolderIsLookedIntoOnceChosen() async {
        let picker = picker(location: "/h")
        var chosen: [String] = []
        picker.onChosen = { chosen.append($0) }
        await picker.start()
        picker.browser.selection = "Documents"
        await settle(picker)
        #expect(picker.destination?.state == .unchecked && picker.canChoose)
        #expect(await picker.choose())
        #expect(chosen == ["/h/Documents"])
    }

    @Test func aRefusedQuestionIsShownUntilThePathChanges() async {
        let picker = picker(name: "")
        #expect(picker.name == nil)
        await picker.start()
        host.refusal.withLock { $0 = ProtocolError(code: .invalidRequest, message: "Not an absolute path") }
        picker.pathText = "here"
        await settle(picker)
        #expect(picker.error != nil && !picker.canChoose)
        #expect(await !picker.choose())
        host.refusal.withLock { $0 = nil }
        picker.pathText = "/h/Code"
        #expect(picker.error == nil)
        #expect(await picker.choose())
    }

    /// #544: the daemon's warning, as long as its answer stands.
    @Test func theRiskIsTheAnswers() async {
        let picker = LocationPickerModel(
            location: nil, name: "app", hostName: "Studio", isLocal: false, browse: { [host] in try await host.browse($0) },
            check: { parent, _, _ in
                if parent == "/refused" { throw ProtocolError(code: .invalidRequest, message: "no") }
                return HostDestination(path: parent + "/app", parent: parent, home: "/h", state: .newFolder, risk: parent == "/h/Code" ? nil : .iCloud)
            },
            clock: clock)
        await picker.start()
        await settle(picker)
        #expect(picker.destination != nil && picker.risk == nil)
        picker.pathText = "/h/Desktop"
        #expect(picker.risk == nil, "not asked yet")
        await settle(picker)
        #expect(picker.risk == .iCloud && picker.canChoose, "warned, not refused")
        picker.pathText = "/refused"
        await settle(picker)
        #expect(picker.error != nil && picker.risk == nil)
    }

    /// The view's task is cancelled when a push makes it disappear for a moment.
    @Test func itOpensAlthoughTheViewsTaskWasCancelled() async {
        let picker = picker()
        let start = Task { await picker.start() }
        start.cancel()
        await start.value
        #expect(picker.pathText == "~/Code")
    }

    @Test func startingAgainKeepsTheFolderShown() async {
        let picker = picker()
        await picker.start()
        await picker.browser.open("/h")
        await picker.start()
        #expect(picker.browser.directory?.path == "/h")
    }
}
