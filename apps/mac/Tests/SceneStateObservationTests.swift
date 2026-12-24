import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// #632: a `SceneModel` write wakes only readers of the part it changed; `state` (persistence) wakes on every real write.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SceneStateObservationTests {
    static let host = HostID(rawValue: "h")
    static let terminal = TerminalID(host: host, local: "t")
    static let agentA = AgentID(host: host, local: "aa")
    static let agentB = AgentID(host: host, local: "ab")

    static func session(_ local: String) -> Session {
        var session = Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: local,
            workspace: .root, status: .idle, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        session.layout = SessionLayout(main: [.diff, .files], bottom: [.terminal(terminal)])
        return session
    }

    static let a = session("a")
    static let b = session("b")

    /// Counts wakes of `read`. A wake ends the tracking; `arm()` re-reads (as a view body does after a wake) and is a
    /// no-op while still tracking, so each write counts at most once.
    private final class Wakes: Sendable {
        private struct Count { var wakes = 0, armed = false }
        private let count = Mutex(Count())
        private let read: @MainActor @Sendable () -> Void
        var value: Int { count.withLock { $0.wakes } }

        @MainActor init(_ read: @escaping @MainActor @Sendable () -> Void) {
            self.read = read
            arm()
        }

        @MainActor func arm() {
            guard count.withLock({ count in
                defer { count.armed = true }
                return !count.armed
            }) else { return }
            withObservationTracking { read() } onChange: { [self] in
                count.withLock { count in
                    count.wakes += 1
                    count.armed = false
                }
            }
        }
    }

    /// Readers that view bodies hold for session A, agent A and the window-wide parts.
    private struct Readers {
        let selectionA, focusA, selected, host, draftA, attachmentsA, filesA, frame: Wakes

        @MainActor init(_ scene: SceneModel) {
            selectionA = Wakes { _ = scene.selection(in: SceneStateObservationTests.a) }
            focusA = Wakes { _ = scene.focusedSurface(in: SceneStateObservationTests.a) }
            selected = Wakes { _ = scene.selectedSessionID }
            host = Wakes { _ = scene.selectedHost }
            draftA = Wakes { _ = scene.draft(for: SceneStateObservationTests.agentA) }
            attachmentsA = Wakes { _ = scene.draftAttachments(for: SceneStateObservationTests.agentA) }
            filesA = Wakes { _ = scene.filesState(for: SceneStateObservationTests.a.id) }
            frame = Wakes { _ = scene.simulatorShowsFrame }
        }

        @MainActor func arm() {
            for wakes in [selectionA, focusA, selected, host, draftA, attachmentsA, filesA, frame] { wakes.arm() }
        }

        var all: [Int] {
            [selectionA, focusA, selected, host, draftA, attachmentsA, filesA, frame].map(\.value)
        }
    }

    @Test func aTabChoiceInOneSessionWakesNoReaderOfAnother() {
        let scene = SceneModel()
        let readers = Readers(scene)
        scene.select(.files, in: Self.b)
        scene.setFocus(.terminal(Self.terminal), in: Self.b)
        scene.willOpen(.diff, in: .main, session: Self.b.id)
        #expect(readers.all == [0, 0, 0, 0, 0, 0, 0, 0])
        #expect(scene.selection(in: Self.b).main == .diff)
    }

    @Test func aTabChoiceWakesItsOwnSessionsReaders() {
        let scene = SceneModel()
        let readers = Readers(scene)
        scene.select(.files, in: Self.a)
        #expect(readers.selectionA.value == 1)
        #expect(readers.focusA.value == 1)
        #expect(readers.selected.value == 0)
        #expect(scene.selection(in: Self.a).main == .files)
        #expect(scene.focusedSurface(in: Self.a) == .files)
    }

    @Test func aSelectionChangeWakesNoTabReader() {
        let scene = SceneModel()
        let readers = Readers(scene)
        scene.selectedSessionID = Self.b.id
        #expect(readers.selected.value == 1)
        #expect(readers.selectionA.value == 0)
        #expect(readers.focusA.value == 0)
        #expect(readers.draftA.value == 0)
        #expect(scene.selectedSessionID == Self.b.id)
    }

    @Test func draftsAndFilesWakeOnlyTheirOwnReaders() {
        let scene = SceneModel()
        let readers = Readers(scene)
        scene.setDraft("other", for: Self.agentB)
        scene.setFilesState(FilesViewState(selected: "x"), for: Self.b.id)
        #expect(readers.all == [0, 0, 0, 0, 0, 0, 0, 0])

        scene.setDraft("hello", for: Self.agentA)
        #expect(readers.draftA.value == 1)
        #expect(readers.attachmentsA.value == 0)
        #expect(readers.selectionA.value == 0)
        #expect(scene.draft(for: Self.agentA) == "hello")

        readers.arm()
        scene.setFilesState(FilesViewState(selected: "y"), for: Self.a.id)
        #expect(readers.filesA.value == 1)
        #expect(scene.filesState(for: Self.a.id).selected == "y")
        #expect(readers.all == [0, 0, 0, 0, 1, 0, 1, 0])  // the draft wake is from before the re-arm
    }

    @Test func windowWidePartsWakeOnlyTheirReaders() {
        let scene = SceneModel()
        let readers = Readers(scene)
        scene.setSimulatorShowsFrame(false)
        #expect(readers.all == [0, 0, 0, 0, 0, 0, 0, 1])
        #expect(!scene.simulatorShowsFrame)
        readers.arm()
        scene.state.setGroup(GroupID(host: Self.host, local: "g"), collapsed: true)
        #expect(readers.all == [0, 0, 0, 0, 0, 0, 0, 1])
    }

    @Test func persistenceSeesEveryRealWriteAndNoEqualOne() {
        let scene = SceneModel()
        let state = Wakes { _ = scene.state }
        let writes: [@MainActor () -> Void] = [
            { scene.setDraft("x", for: Self.agentA) },
            { scene.select(.files, in: Self.b) },
            { scene.state.setGroup(GroupID(host: Self.host, local: "g"), collapsed: true) },
            { scene.setSimulatorShowsFrame(false) },
        ]
        for (index, write) in writes.enumerated() {
            write()
            #expect(state.value == index + 1)
            state.arm()
        }
        scene.state = scene.state
        scene.setDraft("x", for: Self.agentA)
        #expect(state.value == writes.count)
        #expect(scene.state.draft(for: Self.agentA) == "x")
    }

    @Test func aWholeStateWriteUpdatesEveryChangedPart() {
        let scene = SceneModel()
        scene.setDraft("old", for: Self.agentB)
        let readers = Readers(scene)
        let draftB = Wakes { _ = scene.draft(for: Self.agentB) }
        var restored = ClientSceneState(selectedHost: .remote("r"), selectedSession: Self.a.id, simulatorShowsFrame: false)
        restored.select(.files, in: Self.a)
        restored.setFocus(.terminal(Self.terminal), in: Self.a)
        restored.setDraft("draft", for: Self.agentA)
        restored.setFilesState(FilesViewState(selected: "f"), for: Self.a.id)
        scene.state = restored

        #expect(readers.all == [1, 1, 1, 1, 1, 0, 1, 1])
        #expect(draftB.value == 1)
        #expect(scene.selectedHost == .remote("r"))
        #expect(scene.selectedSessionID == Self.a.id)
        #expect(scene.selection(in: Self.a).main == .files)
        #expect(scene.selection(in: Self.a).bottom == .terminal(Self.terminal))
        #expect(scene.focusedSurface(in: Self.a) == .terminal(Self.terminal))
        #expect(scene.draft(for: Self.agentA) == "draft")
        #expect(scene.draft(for: Self.agentB) == "")
        #expect(scene.filesState(for: Self.a.id).selected == "f")
        #expect(!scene.simulatorShowsFrame)
        #expect(scene.isSelected(Self.a.id))
    }

    /// The sidebar's state (#1560) wakes its own readers only, and a restored width is shown within its bounds.
    @Test func theSidebarsStateWakesOnlyItsReaders() {
        let scene = SceneModel()
        let readers = Readers(scene)
        let sidebar = Wakes { _ = (scene.sidebarCollapsed, scene.sidebarWidth) }
        scene.state.setDraft("typed", for: Self.agentA)
        #expect(sidebar.value == 0)
        readers.arm()
        let before = readers.all
        scene.toggleSidebar()
        #expect(scene.sidebarCollapsed && scene.state.sidebarCollapsed)
        scene.setSidebarWidth(320)
        #expect(scene.sidebarWidth == 320 && scene.state.sidebarWidth == 320)
        #expect(sidebar.value > 0 && readers.all == before)
        var restored = ClientSceneState()
        restored.sidebarWidth = 9000
        scene.state = restored
        #expect(!scene.sidebarCollapsed && scene.sidebarWidth == SidebarWidth.range.upperBound)
    }

    /// A write made by an observer while an outer write is still updating the cells: the cells end at the newest state.
    @Test func aWriteFromAnObserverLeavesTheCellsAtTheNewestState() {
        let scene = SceneModel()
        withObservationTracking { _ = scene.selection(in: Self.a) } onChange: {
            MainActor.assumeIsolated { scene.setDraft("nested", for: Self.agentA) }
        }
        var next = scene.state
        next.select(.files, in: Self.a)
        next.setDraft("outer", for: Self.agentA)
        scene.state = next
        #expect(scene.state.draft(for: Self.agentA) == "nested")
        #expect(scene.draft(for: Self.agentA) == "nested")
        #expect(scene.selection(in: Self.a).main == .files)
    }

    /// What a view takes once (a composer's initial text) is read without observing: a later draft save wakes no one.
    @Test func anUnobservedReadWakesOnNoWrite() {
        let scene = SceneModel()
        scene.setDraft("first", for: Self.agentA)
        let initial = Wakes { _ = scene.unobservedState.draft(for: Self.agentA) }
        #expect(scene.unobservedState.draft(for: Self.agentA) == "first")
        scene.setDraft("second", for: Self.agentA)
        scene.select(.files, in: Self.a)
        #expect(initial.value == 0)
        #expect(scene.unobservedState.draft(for: Self.agentA) == "second")
    }
}
