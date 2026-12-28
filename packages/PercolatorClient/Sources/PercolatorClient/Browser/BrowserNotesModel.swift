import CoreGraphics
import Foundation
import Observation
import PercolatorProtocol

/// Notes mode of one browser tab in one window (#1646): the element under the pointer or taken by a tap, the tab's notes with where their
/// elements are now, the open editor and the message. Points are fractions of the page's view (`PageElement`). Follows the
/// tab only while the mode is on and its tab shown. The notes are the daemon's; the message is this window's.
@MainActor @Observable
public final class BrowserNotesModel {
    /// The open note editor.
    public struct Editing: Equatable, Sendable {
        public let id: String
        public fileprivate(set) var text: String
        /// The text last saved: an editor nobody typed in never overwrites another client's change.
        fileprivate var saved: String
    }

    public enum Outcome {
        case sent(to: AgentID)
        case failed(any Error)
        /// The tab holds the most notes it can.
        case full
    }

    /// Between two looks at where the noted elements are: often while the page moves, else for what moves by itself.
    static let idlePause: Duration = .seconds(1)
    static let movingPause: Duration = .milliseconds(50)
    static let movingPasses = 20
    /// How far the pointer moves (of the view) before it takes over from the keys.
    static let pickTolerance = 0.02
    private static let maxPendingMoves = 8

    public let key: BrowserTabKey
    public private(set) var isActive = false
    /// Every unsent note of the tab, whatever its page.
    public private(set) var notes: [PromptNote] = []
    /// The element a click or Return would add.
    public private(set) var candidate: PageElement?
    /// Where the notes of the shown page are now, by note.
    public private(set) var pins: [String: PageElement] = [:]
    public private(set) var editing: Editing?
    public private(set) var isAdding = false
    public private(set) var isSending = false
    public private(set) var outcome: Outcome?
    /// What goes above the notes.
    public var message = ""

    /// Views showing the tab: one moved between regions appears in the new place before it leaves the old one.
    private var showing = 0
    /// What a finger took (#1647); nil: the pointer or the keys did.
    private var tapped: Tap?
    /// Picked here and not in the mirror yet.
    private var pickedAgent: AgentID?

    @ObservationIgnored private let source: any BrowserNotesSource
    @ObservationIgnored private let topic: SessionTopic?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var follow: Follow?
    /// +1 whenever what was looked up no longer counts: another page, or no longer following.
    @ObservationIgnored private var epoch = 0
    /// +1 with every change of `notes`: an older list's answer is dropped.
    @ObservationIgnored private var notesVersion = 0
    @ObservationIgnored private var listTask: Task<Void, Never>?

    @ObservationIgnored private var pointer: CGPoint?
    @ObservationIgnored private var hoverWanted: CGPoint?
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    /// The keys or a tap chose `candidate`: hovers wait until the pointer moves away from `pickOrigin`.
    @ObservationIgnored public private(set) var isPicked = false
    @ObservationIgnored private var pickOrigin: CGPoint?
    /// +1 whenever a pick starts or ends: a lookup of before it is dropped.
    @ObservationIgnored private var pickSerial = 0
    /// The tap whose element is being looked up.
    @ObservationIgnored private var asked: AskedTap?
    @ObservationIgnored private var pendingMoves: [PageElementQuery.Move] = []
    @ObservationIgnored private var moveTask: Task<Void, Never>?

    @ObservationIgnored private var movingLeft = 0
    @ObservationIgnored private var pinPause: Task<Void, Never>?
    /// Something changed since the last look began.
    @ObservationIgnored private var looksAgain = false
    /// The note just added, whose editor opens once it arrives.
    @ObservationIgnored private var editorAwaits: String?

    /// Changes go to the daemon one after the other, and before a send.
    @ObservationIgnored private var writes: Task<Void, Never>?
    /// Texts not saved yet, by note.
    @ObservationIgnored private var unsaved: [String: String] = [:]
    /// Those of `unsaved` whose last save failed.
    @ObservationIgnored private var failedSaves: Set<String> = []
    /// Why the last picked agent could not be saved.
    @ObservationIgnored private var agentFailure: (any Error)?

    private struct Tap {
        /// Where, moving with the page.
        var point: CGPoint
        /// What was there, whatever `move` made of it since.
        let element: PageElement
    }

    private struct AskedTap {
        let point: CGPoint
        let serial: Int
        /// Tapped again before the answer: that one adds.
        var addsNote = false
    }

    /// What runs while following. Its own topic hold: the next follow never waits for this one's farewell.
    private struct Follow {
        let hold: TopicHold
        let tasks: [Task<Void, Never>]
    }

    public init(
        key: BrowserTabKey, source: any BrowserNotesSource, topic: SessionTopic? = nil, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.key = key
        self.source = source
        self.topic = topic
        self.clock = clock
    }

    isolated deinit { stopFollowing() }

    private var session: Session? { source.session(key.session) }
    private var tab: BrowserTab? { session?.browserTabs?.first { $0.id == key.tab } }

    // MARK: The mode

    public func toggle() {
        if isActive { deactivate() } else { activate() }
    }

    public func activate() {
        guard !isActive, tab != nil else { return }
        isActive = true
        outcome = nil
        updateFollowing()
    }

    /// Ends the mode; notes and message stay.
    public func deactivate() {
        guard isActive else { return }
        closeEditor()
        isActive = false
        updateFollowing()
    }

    /// A view of the tab came on screen, or left it. Hidden, the mode and its editor stay as they are.
    public func setShown(_ shown: Bool) {
        showing = max(0, showing + (shown ? 1 : -1))
        if showing == 0 { saveEditor() }
        updateFollowing()
    }

    /// Esc: closes the editor, else lets go of what a tap took, else closes the mode.
    public func escape() {
        if editing != nil { closeEditor() } else if isTapped { dropPick() } else { deactivate() }
    }

    public func dismissOutcome() { outcome = nil }

    private func updateFollowing() {
        if isActive, showing > 0 { startFollowing() } else { stopFollowing() }
    }

    private func startFollowing() {
        guard follow == nil else { return }
        saveFailed()
        let hold = TopicHold(topic)
        let events = source.browserNotesEvents(for: key.tab)
        let source = source
        let links = Observations { @MainActor in source.linkGeneration }
        var link = source.linkGeneration
        let pages = Observations { @MainActor [weak self] in self?.tab?.url }
        var page = tab?.url
        follow = Follow(hold: hold, tasks: [
            Task { [weak self] in
                guard !Task.isCancelled else { return }
                await hold.join()
                guard !Task.isCancelled else { return }
                self?.list()
                for await notes in events {
                    guard let self, !Task.isCancelled else { return }
                    self.receive(notes.notes)
                }
            },
            Task { [weak self] in
                for await generation in links {
                    guard let self, !Task.isCancelled else { return }
                    guard generation != link else { continue }
                    link = generation
                    self.list()
                    self.saveFailed()
                }
            },
            Task { [weak self] in
                for await url in pages {
                    guard let self, !Task.isCancelled else { return }
                    guard let url else { return self.deactivate() }
                    defer { page = url }
                    if let page, !BrowserURL.isSameDocument(page, url) { self.pageChanged() }
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.lookAtPins()
                    guard !Task.isCancelled, let pause = self?.pauseBeforePins() else { return }
                    await withTaskCancellationHandler { await pause.value } onCancel: { pause.cancel() }
                }
            },
        ])
    }

    private func stopFollowing() {
        guard let follow else { return }
        self.follow = nil
        for task in follow.tasks { task.cancel() }
        listTask?.cancel()
        pinPause?.cancel()
        pointer = nil
        editorAwaits = nil
        forgetPage()
        Task { await follow.hold.leave() }
    }

    private func pageChanged() {
        forgetPage()
        hoverWanted = pointer
        pumpHover()
        lookSoon()
    }

    private func forgetPage() {
        epoch += 1
        endPick()
        candidate = nil
        pins = [:]
        hoverWanted = nil
        pendingMoves = []
        movingLeft = 0
    }

    // MARK: Notes

    private func list() {
        listTask?.cancel()
        let version = notesVersion
        listTask = Task { [weak self, source, key] in
            do {
                let answer = try await source.browserNotes(of: key.tab)
                guard let self, !Task.isCancelled, version == self.notesVersion else { return }
                self.receive(answer.notes)
            } catch let error as ProtocolError {
                guard let self, !Task.isCancelled else { return }
                self.outcome = .failed(error)
            } catch {
                // The connection went: the next one lists again.
            }
        }
    }

    private func receive(_ received: [PromptNote]) {
        notesVersion += 1
        notes = received.map { note in
            guard let text = unsaved[note.id] else { return note }
            var note = note
            note.text = text
            return note
        }
        let ids = Set(notes.map(\.id))
        pins = pins.filter { ids.contains($0.key) }
        if let open = editing, !ids.contains(open.id) { editing = nil }
        if let awaited = editorAwaits, let note = notes.first(where: { $0.id == awaited }) { openEditor(note) }
        lookSoon()
    }

    // MARK: Pointer

    /// The pointer over the page; nil once it left.
    public func pointerMoved(to point: CGPoint?) {
        guard follow != nil else { return }
        pointer = point
        guard let point else {
            hoverWanted = nil
            if !isPicked { candidate = nil }
            return
        }
        if isPicked {
            guard let origin = pickOrigin else {
                pickOrigin = point
                return
            }
            guard !Self.isNear(origin, point) else { return }
            endPick()
        }
        hoverWanted = point
        pumpHover()
    }

    /// One hover at a time: the daemon answers a newer one's rival with `superseded`.
    private func pumpHover() {
        guard hoverTask == nil, let point = hoverWanted, follow != nil else { return }
        hoverWanted = nil
        let (epoch, serial) = (epoch, pickSerial)
        let params = BrowserNoteLookupParams(tabID: key.tab, query: PageElementQuery(x: point.x, y: point.y), hover: true)
        hoverTask = Task { [weak self, source] in
            let found = try? await source.lookUpPageElement(params)
            guard let self else { return }
            self.hoverTask = nil
            if let found, found.superseded != true, epoch == self.epoch, serial == self.pickSerial, self.pointer != nil {
                self.candidate = found.element
            }
            self.pumpHover()
        }
    }

    private static func isNear(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) <= pickTolerance && abs(a.y - b.y) <= pickTolerance
    }

    // MARK: Keys

    /// Goes to the parent of the highlighted element, or to its child under the pointer (or the tap). Nothing there keeps it; without an
    /// element, the one under the pointer (or in the middle) is taken.
    public func move(_ move: PageElementQuery.Move) {
        guard follow != nil, pendingMoves.count < Self.maxPendingMoves else { return }
        pendingMoves.append(move)
        pumpMoves()
    }

    private func pumpMoves() {
        guard moveTask == nil, !pendingMoves.isEmpty, follow != nil else { return }
        let move = pendingMoves.removeFirst()
        let aim = tapped?.point ?? pointer
        var query = PageElementQuery(x: aim?.x ?? 0.5, y: aim?.y ?? 0.5)
        if let candidate, !candidate.selector.isEmpty {
            query = PageElementQuery(
                x: move == .child ? aim.map { Double($0.x) } : nil, y: move == .child ? aim.map { Double($0.y) } : nil,
                selector: candidate.selector, move: move)
        }
        if !isPicked {
            isPicked = true
            pickOrigin = pointer
            pickSerial += 1
            hoverWanted = nil
        }
        let (epoch, serial) = (epoch, pickSerial)
        let params = BrowserNoteLookupParams(tabID: key.tab, query: query)
        moveTask = Task { [weak self, source] in
            let found = try? await source.lookUpPageElement(params)
            guard let self else { return }
            self.moveTask = nil
            if epoch == self.epoch, serial == self.pickSerial {
                if let element = found?.element { self.candidate = element }
                if self.candidate == nil { self.endPick() }
            }
            self.pumpMoves()
        }
    }

    private func endPick() {
        guard isPicked else { return }
        isPicked = false
        pickOrigin = nil
        tapped = nil
        pickSerial += 1
        pendingMoves = []
    }

    // MARK: Touch

    /// `candidate` came from a tap: it waits for a second one, or for `addCandidate()`.
    public var isTapped: Bool { tapped != nil && candidate != nil }

    /// A finger has no hover: a tap takes the element at `point`, a second one on it adds the note.
    public func tap(at point: CGPoint) {
        guard follow != nil, !isAdding, !isSending else { return }
        if let asked, asked.serial == pickSerial, Self.isNear(asked.point, point) {
            self.asked?.addsNote = true
            return
        }
        closeEditor()
        outcome = nil
        pointer = nil
        hoverWanted = nil
        pendingMoves = []
        pickSerial += 1
        let (epoch, serial) = (epoch, pickSerial)
        asked = AskedTap(point: point, serial: serial)
        let lookup = look(PageElementQuery(x: point.x, y: point.y))
        Task { [weak self] in
            let answer = await lookup.result
            guard let self, epoch == self.epoch, serial == self.pickSerial else { return }
            let addsNote = self.asked?.addsNote == true
            self.asked = nil
            switch answer {
            case .success(let found):
                self.tapFound(found.element, at: point)
                if addsNote, self.isTapped { self.addCandidate() }
            case .failure(let error as ProtocolError) where error.code == .notFound: self.dropPick()
            case .failure(let error): self.outcome = .failed(error)
            }
        }
    }

    private func tapFound(_ element: PageElement?, at point: CGPoint) {
        guard let element else { return dropPick() }
        if let tapped, let candidate, Self.isSame(element, tapped.element) || Self.isSame(element, candidate) { return addCandidate() }
        isPicked = true
        pickOrigin = nil
        candidate = element
        tapped = Tap(point: point, element: element)
    }

    /// Lets go of the highlighted element.
    public func dropPick() {
        endPick()
        pickSerial += 1
        candidate = nil
    }

    private static func isSame(_ a: PageElement, _ b: PageElement) -> Bool {
        guard a.selector.isEmpty, b.selector.isEmpty else { return a.selector == b.selector }
        return a.tag == b.tag && isNear(CGPoint(x: a.x, y: a.y), CGPoint(x: b.x, y: b.y))
            && isNear(CGPoint(x: a.width, y: a.height), CGPoint(x: b.width, y: b.height))
    }

    // MARK: Adding

    /// Adds a note to the element at `point`, or to the one picked with the keys while the pointer stayed (never what a
    /// finger took elsewhere).
    public func click(at point: CGPoint) {
        guard follow != nil else { return }
        pointer = point
        if isPicked, tapped == nil, pickOrigin.map({ Self.isNear($0, point) }) ?? true, let picked = candidate?.selector, !picked.isEmpty {
            add(PageElementQuery(selector: picked))
        } else {
            add(PageElementQuery(x: point.x, y: point.y))
        }
    }

    /// Return: adds a note to the highlighted element.
    public func addCandidate() {
        guard follow != nil, let candidate else { return }
        if !candidate.selector.isEmpty {
            add(PageElementQuery(selector: candidate.selector))
        } else if let place = tapped?.point ?? pointer {
            add(PageElementQuery(x: place.x, y: place.y))
        }
    }

    private func add(_ query: PageElementQuery) {
        guard !isAdding, !isSending else { return }
        closeEditor()
        guard notes.count < PromptNotes.maxNotes else {
            outcome = .full
            return
        }
        outcome = nil
        isAdding = true
        let (epoch, version) = (epoch, notesVersion)
        Task { [weak self, source, key] in
            do {
                let note = try await source.addBrowserNote(BrowserNoteAddParams(tabID: key.tab, query: query, text: ""))
                guard let self else { return }
                self.isAdding = false
                guard self.follow != nil else { return }
                if epoch == self.epoch, case .element(let element) = note.target {
                    // No pointer is over it: nothing stays highlighted.
                    if self.tapped != nil { self.candidate = nil }
                    self.endPick()
                    self.pins[note.id] = element
                }
                self.editorAwaits = note.id
                // The daemon publishes the note before it answers: after any event, only an event may bring it.
                if let known = self.notes.first(where: { $0.id == note.id }) {
                    self.openEditor(known)
                } else if version == self.notesVersion {
                    self.receive(self.notes + [note])
                }
            } catch {
                guard let self else { return }
                self.isAdding = false
                self.outcome = .failed(error)
            }
        }
    }

    // MARK: Editing

    /// Opens the editor of a note; the one open before is saved.
    public func edit(_ id: String) {
        guard isActive, !isSending, editing?.id != id, let note = notes.first(where: { $0.id == id }) else { return }
        openEditor(note)
    }

    private func openEditor(_ note: PromptNote) {
        closeEditor()
        editorAwaits = nil
        editing = Editing(id: note.id, text: note.text, saved: note.text)
    }

    /// A text typed for a note whose editor isn't the open one is dropped.
    public func setEditingText(_ text: String, of id: String) {
        guard editing?.id == id, editing?.text != text else { return }
        editing?.text = Self.clipped(text)
    }

    /// Saves and closes the open editor; the note stays, also without text.
    public func closeEditor() {
        saveEditor()
        editing = nil
    }

    /// Saves what was typed so far; the editor stays open. Also for an app that leaves the front.
    public func saveEditor() {
        // Changed, or what an earlier save failed to bring over.
        guard let open = editing, open.text != open.saved || unsaved[open.id] != nil else { return }
        let failedBefore = failedSaves.contains(open.id)
        editing?.saved = open.text
        unsaved[open.id] = open.text
        if let index = notes.firstIndex(where: { $0.id == open.id }) { notes[index].text = open.text }
        write { try await $0.save(open.id) } failed: { model in
            // Nothing typed is lost: the editor comes back with it, unless another one is open. Only once: Esc must get out.
            guard !failedBefore, model.editing == nil, model.isActive, let text = model.unsaved[open.id] else { return }
            model.editing = Editing(id: open.id, text: text, saved: text)
        }
    }

    /// Sends a note's unsaved text; nothing when a newer save already did, or the note is gone.
    private func save(_ id: String) async throws {
        guard let text = unsaved[id] else { return }
        do {
            try await source.editBrowserNote(BrowserNoteEditParams(tabID: key.tab, id: id, text: text))
        } catch let error as ProtocolError where error.code == .notFound {
        } catch {
            failedSaves.insert(id)
            throw error
        }
        failedSaves.remove(id)
        if unsaved[id] == text { unsaved[id] = nil }
    }

    /// What earlier saves failed to bring over goes again: a new link, or the mode opened again.
    private func saveFailed() {
        for id in failedSaves.sorted() { write { try await $0.save(id) } }
    }

    private static func clipped(_ text: String) -> String {
        guard text.utf8.count > PromptNote.maxTextBytes else { return text }
        var bytes = 0
        return String(text.prefix { character in
            bytes += character.utf8.count
            return bytes <= PromptNote.maxTextBytes
        })
    }

    public func remove(_ id: String) {
        guard !isSending else { return }
        if editing?.id == id { editing = nil }
        unsaved[id] = nil
        failedSaves.remove(id)
        write { model in
            do {
                try await model.source.removeBrowserNote(BrowserNoteTarget(tabID: model.key.tab, id: id))
            } catch let error as ProtocolError where error.code == .notFound {
                model.list()
            }
        }
    }

    private func write(
        _ change: @escaping @MainActor (BrowserNotesModel) async throws -> Void, failed: @escaping @MainActor (BrowserNotesModel) -> Void = { _ in }
    ) {
        let previous = writes
        // Holds the model: a text typed last is saved also when its window closes.
        writes = Task {
            await previous?.value
            do {
                try await change(self)
            } catch {
                self.outcome = .failed(error)
                failed(self)
            }
        }
    }

    // MARK: Sending

    /// Something to send: a note, and a text in one or above them.
    public var canSend: Bool {
        guard !notes.isEmpty, !isSending, !isAdding else { return false }
        return ([message, editing?.text ?? ""] + notes.filter { $0.id != editing?.id }.map(\.text)).contains { !Self.trimmed($0).isEmpty }
    }

    /// Who the notes go to; nil: the person has to choose.
    public func recipient(lastViewed: AgentID?) -> AgentID? {
        guard let session, let tab else { return nil }
        if let pickedAgent, session.agents.contains(where: { $0.id == pickedAgent }) { return pickedAgent }
        return session.notesRecipient(of: tab, lastViewed: lastViewed)
    }

    /// The tab's notes go to `agent` from now on.
    public func setAgent(_ agent: AgentID) {
        guard !isSending else { return }
        pickedAgent = agent
        write { model in
            defer { if model.pickedAgent == agent { model.pickedAgent = nil } }
            do {
                try await model.source.setBrowserNotesAgent(BrowserNoteAgentParams(tabID: model.key.tab, agentID: agent))
                model.agentFailure = nil
            } catch {
                model.agentFailure = error
                throw error
            }
        }
    }

    /// Sends every note as one prompt, after what is still being saved. Sent, the mode closes; refused, everything stays.
    public func send(lastViewed: AgentID?, delivery: PromptDelivery = .now) {
        guard canSend, let agent = recipient(lastViewed: lastViewed) else { return }
        closeEditor()
        outcome = nil
        agentFailure = nil
        isSending = true
        let text = message
        let changes = writes
        Task {
            defer { isSending = false }
            await changes?.value
            do {
                for id in unsaved.keys.sorted() { try await save(id) }
                // The daemon would send them to the agent before the pick.
                if let agentFailure { throw agentFailure }
                guard session?.agents.contains(where: { $0.id == agent }) == true else {
                    throw ProtocolError(code: .notFound, message: "No agent")
                }
                let above = Self.trimmed(text)
                try await source.sendBrowserNotes(BrowserNoteSendParams(
                    tabID: key.tab, message: above.isEmpty ? nil : above, lastViewed: session?.recipient(for: lastViewed), delivery: delivery))
                if message == text { message = "" }
                editing = nil
                deactivate()
                outcome = .sent(to: agent)
            } catch {
                outcome = .failed(error)
            }
        }
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: Pins

    /// The notes taken on the page the tab shows.
    public var pageNotes: [PromptNote] {
        guard let url = tab?.url else { return [] }
        return notes.filter { note in note.view.map { BrowserURL.isSameDocument($0.url, url) } ?? false }
    }

    /// The page scrolled or zoomed: its elements are looked up closely until it rests.
    public func pageMoved() {
        guard follow != nil else { return }
        // Moving already: the next look is a short pause away, however often this is called.
        let wasMoving = movingLeft > 0
        movingLeft = Self.movingPasses
        if !wasMoving { lookSoon() }
    }

    /// Ends the pause between two looks; during a look, skips the one after it.
    private func lookSoon() {
        looksAgain = true
        pinPause?.cancel()
    }

    private func pauseBeforePins() -> Task<Void, Never> {
        guard !looksAgain else { return Task {} }
        let pause = movingLeft > 0 ? Self.movingPause : Self.idlePause
        if movingLeft > 0 { movingLeft -= 1 }
        let task = Task { [clock] in _ = try? await clock.sleep(for: pause) }
        pinPause = task
        return task
    }

    private func lookAtPins() async {
        looksAgain = false
        let epoch = epoch
        lookAtCandidate()
        let shown = pageNotes
        let lookups = shown.compactMap { note -> (String, Task<BrowserNoteFound, any Error>)? in
            guard case .element(let element) = note.target, !element.selector.isEmpty else { return nil }
            return (note.id, look(PageElementQuery(selector: element.selector)))
        }
        var view: PageView?
        for (id, lookup) in lookups {
            let answer = await lookup.result
            guard epoch == self.epoch, !Task.isCancelled else { continue }
            switch answer {
            case .success(let found):
                view = found.view ?? view
                // Gone from the page, until it comes back.
                setPin(id, notes.contains { $0.id == id } ? found.element : nil)
            case .failure(let error as ProtocolError) where error.code == .notFound: setPin(id, nil)
            case .failure: break
            }
        }
        let fixed = shown.filter { if case .element(let element) = $0.target { element.selector.isEmpty } else { false } }
        guard !fixed.isEmpty else { return }
        if view == nil { view = try? await look(PageElementQuery(selector: [":root"])).value.view }
        guard let view, epoch == self.epoch, !Task.isCancelled else { return }
        for note in fixed where notes.contains(where: { $0.id == note.id }) { setPin(note.id, Self.scrolled(note, to: view)) }
    }

    /// Only a change wakes the views.
    private func setPin(_ id: String, _ element: PageElement?) {
        if pins[id] != element { pins[id] = element }
    }

    /// The highlight follows a moving page too.
    private func lookAtCandidate() {
        guard movingLeft > 0 else { return }
        if !isPicked {
            hoverWanted = pointer
            pumpHover()
        } else if let selector = candidate?.selector, !selector.isEmpty {
            let (epoch, serial) = (epoch, pickSerial)
            let lookup = look(PageElementQuery(selector: selector))
            Task { [weak self] in
                guard let element = try? await lookup.value.element, let self, epoch == self.epoch, serial == self.pickSerial,
                      let before = self.candidate, before.selector == selector else { return }
                self.candidate = element
                self.tapped?.point.x += element.x - before.x
                self.tapped?.point.y += element.y - before.y
            }
        } else if tapped != nil {
            // It can't be found again, and nothing says where it went.
            dropPick()
        }
    }

    private func look(_ query: PageElementQuery) -> Task<BrowserNoteFound, any Error> {
        let params = BrowserNoteLookupParams(tabID: key.tab, query: query)
        return Task { [source] in try await source.lookUpPageElement(params) }
    }

    /// Where a note's element is after scrolling, when it can't be asked for: it moved with the page.
    private static func scrolled(_ note: PromptNote, to now: PageView) -> PageElement? {
        guard case .element(var element) = note.target, let then = note.view, now.width > 0, now.height > 0 else { return nil }
        element.x = (element.x * then.width + then.scrollX - now.scrollX) / now.width
        element.y = (element.y * then.height + then.scrollY - now.scrollY) / now.height
        element.width *= then.width / now.width
        element.height *= then.height / now.height
        element.isShown = element.x < 1 && element.y < 1 && element.x + element.width > 0 && element.y + element.height > 0
        return element
    }
}

extension Session {
    /// Who `tab`'s notes go to when sent from a window whose last viewed agent is `lastViewed`: `BrowserTab.noteRecipient`,
    /// and the default agent for a window that viewed none.
    public func notesRecipient(of tab: BrowserTab, lastViewed: AgentID?) -> AgentID? {
        tab.noteRecipient(among: agents, lastViewed: recipient(for: lastViewed))
    }
}
