import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Remote images of a panel tab (#1663, ADR 0071): what an image's place shows, when it is asked for, and what is kept.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelImagesTests {
    typealias Source = PanelTabModelTests.FakeSource
    static let shot = URL(string: "https://img.example.com/shot.png")!
    static let other = URL(string: "https://cdn.example.org/a.gif")!

    private func view(hosts: [String]?, at seconds: TimeInterval = 1) -> PanelView {
        var view = PanelTabModelTests.view(nil, at: seconds)
        view.imageHosts = hosts
        return view
    }

    private func started(hosts: [String]?, _ source: Source = Source()) async -> (PanelTabModel, Source) {
        source.answer = .success(view(hosts: hosts))
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source)
        model.start()
        await waitUntil { model.phase == .live }
        return (model, source)
    }

    @Test func aHostNotAllowedAsksForNothing() async {
        let (model, source) = await started(hosts: [])
        let entry = model.imageEntry(Self.shot)
        model.setImage(entry, visible: true, in: UUID())
        #expect(model.showsImages)
        #expect(model.shownImage(entry) == .notAllowed(host: "img.example.com"))
        #expect(source.imageRequests.isEmpty)
        await model.stop()
    }

    @Test func anOlderDaemonShowsNoImages() async {
        let (model, _) = await started(hosts: nil)
        #expect(!model.showsImages)
        await model.stop()
    }

    @Test(arguments: ["http://img.example.com/a.png", "https://img.example.com:8443/a.png", "https://u@img.example.com/a.png"])
    func anAddressThatCantBeAskedForIsRefusedAndNotSent(address: String) async throws {
        let (model, source) = await started(hosts: ["img.example.com"])
        let entry = model.imageEntry(try #require(URL(string: address)))
        model.setImage(entry, visible: true, in: UUID())
        #expect(model.shownImage(entry) == .refused(nil))
        #expect(source.imageRequests.isEmpty)
        await model.stop()
    }

    @Test func aTooLongAddressIsRefused() async throws {
        let (model, _) = await started(hosts: ["img.example.com"])
        let long = try #require(URL(string: Self.shot.absoluteString + "?q=" + String(repeating: "a", count: PanelImageParams.maxURLBytes)))
        #expect(model.shownImage(model.imageEntry(long)) == .refused(nil))
        await model.stop()
    }

    @Test func anAllowedImageLoadsOnceShownAndStaysAcrossRefreshes() async {
        let (model, source) = await started(hosts: ["img.example.com"])
        let entry = model.imageEntry(Self.shot)
        #expect(model.shownImage(entry) == .loading)
        #expect(source.imageRequests.isEmpty, "nothing shows it yet")
        model.setImage(entry, visible: true, in: UUID())
        await waitUntil { model.shownImage(entry) == .loaded(Data(Self.shot.absoluteString.utf8)) }
        source.emit(view(hosts: ["img.example.com"], at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        model.setImage(model.imageEntry(Self.shot), visible: true, in: UUID())
        #expect(model.imageEntry(Self.shot) === entry)
        #expect(source.imageRequests == [Self.shot.absoluteString])
        await model.stop()
    }

    @Test func allowingAHostLoadsItsShownImagesOnly() async {
        let (model, source) = await started(hosts: [])
        let entry = model.imageEntry(Self.shot)
        let elsewhere = model.imageEntry(Self.other)
        let unseen = model.imageEntry(URL(string: "https://img.example.com/unseen.png")!)
        for shown in [entry, elsewhere] { model.setImage(shown, visible: true, in: UUID()) }
        model.allowImageHost("img.example.com")
        model.allowImageHost("img.example.com")
        #expect(model.isAllowingImageHost("img.example.com"))
        await waitUntil { !model.isAllowingImageHost("img.example.com") }
        #expect(source.imageHostChanges.map(\.host) == ["img.example.com"] && source.imageHostChanges.allSatisfy(\.allowed))
        source.emit(view(hosts: ["img.example.com"], at: 2))
        await waitUntil { if case .loaded = model.shownImage(entry) { true } else { false } }
        #expect(model.shownImage(elsewhere) == .notAllowed(host: "cdn.example.org"))
        #expect(model.shownImage(unseen) == .loading)
        #expect(source.imageRequests == [Self.shot.absoluteString])
        await model.stop()
    }

    @Test func aRefusedAllowShowsWhy() async {
        let (model, source) = await started(hosts: [])
        source.imageHostResult = .failure(ProtocolError(code: .internalError, message: "Couldn't save the host"))
        model.allowImageHost("img.example.com")
        await waitUntil { model.actionError == "Couldn't save the host" }
        #expect(!model.isAllowingImageHost("img.example.com"))
        await model.stop()
    }

    @Test func aHostTakenBackKeepsNothingEvenAnAnswerOnItsWay() async {
        let (model, source) = await started(hosts: ["img.example.com"])
        source.holdsImages = true
        let entry = model.imageEntry(Self.shot)
        model.setImage(entry, visible: true, in: UUID())
        await waitUntil { source.heldImages.count == 1 }
        source.emit(view(hosts: [], at: 2))
        await waitUntil { model.imageHosts == [] }
        source.resumeImages()
        await Task.yield()
        #expect(model.shownImage(entry) == .notAllowed(host: "img.example.com"))
        #expect(entry.load == .idle)
        await model.stop()
    }

    @Test func aFailedImageStaysFailedUntilTryAgain() async {
        let source = Source()
        source.imageAnswers[Self.shot.absoluteString] = .success(PanelImage(state: .failed, message: "The server answered 404"))
        let (model, _) = await started(hosts: ["img.example.com"], source)
        let entry = model.imageEntry(Self.shot)
        let shown = UUID()
        model.setImage(entry, visible: true, in: shown)
        await waitUntil { model.shownImage(entry) == .failed("The server answered 404") }
        model.setImage(entry, visible: false, in: shown)
        model.setImage(entry, visible: true, in: shown)
        #expect(source.imageRequests.count == 1)
        source.imageAnswers = [:]
        model.retryImage(entry)
        await waitUntil { if case .loaded = model.shownImage(entry) { true } else { false } }
        model.retryImage(entry)
        #expect(source.imageRequests.count == 2)
        await model.stop()
    }

    @Test func dataThatCantBeDrawnFailsAndCanBeTriedAgain() async {
        let (model, source) = await started(hosts: ["img.example.com"])
        let entry = model.imageEntry(Self.shot)
        model.imageUndrawable(entry)
        #expect(model.shownImage(entry) == .loading)
        model.setImage(entry, visible: true, in: UUID())
        await waitUntil { entry.generation == 1 }
        model.imageUndrawable(entry)
        #expect(model.shownImage(entry) == .failed(nil))
        model.retryImage(entry)
        await waitUntil { entry.generation == 2 }
        #expect(source.imageRequests.count == 2)
        await model.stop()
    }

    @Test func aRefusalByTheDaemonSaysWhyAndADenialAsksThePerson() async {
        let source = Source()
        source.imageAnswers[Self.shot.absoluteString] = .success(PanelImage(state: .refused, message: "private"))
        source.imageAnswers[Self.other.absoluteString] = .success(PanelImage(state: .notAllowed))
        let (model, _) = await started(hosts: ["img.example.com", "cdn.example.org"], source)
        let refused = model.imageEntry(Self.shot)
        let denied = model.imageEntry(Self.other)
        for entry in [refused, denied] { model.setImage(entry, visible: true, in: UUID()) }
        await waitUntil { model.shownImage(refused) == .refused("private") && model.shownImage(denied) == .notAllowed(host: "cdn.example.org") }
        source.imageAnswers = [:]
        source.emit(view(hosts: ["cdn.example.org", "img.example.com", "new.example.com"], at: 2))
        await waitUntil { if case .loaded = model.shownImage(denied) { true } else { false } }
        #expect(model.shownImage(refused) == .refused("private"))
        await model.stop()
    }

    @Test func aRefusedRequestShowsItsReason() async {
        let source = Source()
        source.imageAnswers[Self.shot.absoluteString] = .failure(ProtocolError(code: .notFound, message: "No such tab"))
        let (model, _) = await started(hosts: ["img.example.com"], source)
        let entry = model.imageEntry(Self.shot)
        model.setImage(entry, visible: true, in: UUID())
        await waitUntil { model.shownImage(entry) == .failed("No such tab") }
        await model.stop()
    }

    /// A daemon that restarted knows no tree until the panel ran again.
    @Test func anImageAskedBeforeThePanelRanIsAskedAgainWithItsNextView() async {
        let source = Source()
        source.imageAnswers[Self.shot.absoluteString] = .failure(ProtocolError(code: .panelActionGone, message: "The panel doesn't show that image"))
        let (model, _) = await started(hosts: ["img.example.com"], source)
        let entry = model.imageEntry(Self.shot)
        model.setImage(entry, visible: true, in: UUID())
        await waitUntil { entry.load == .waiting }
        #expect(model.shownImage(entry) == .loading)
        source.imageAnswers = [:]
        source.emit(view(hosts: ["img.example.com"], at: 2))
        await waitUntil { if case .loaded = model.shownImage(entry) { true } else { false } }
        #expect(source.imageRequests.count == 2)
        await model.stop()
    }

    /// The view came while the refusal was on its way.
    @Test func aRefusalOlderThanTheViewIsAskedAgainAtOnce() async {
        let source = Source()
        source.imageAnswers[Self.shot.absoluteString] = .failure(ProtocolError(code: .panelActionGone, message: "gone"))
        source.holdsImages = true
        let (model, _) = await started(hosts: ["img.example.com"], source)
        let entry = model.imageEntry(Self.shot)
        model.setImage(entry, visible: true, in: UUID())
        await waitUntil { source.heldImages.count == 1 }
        source.emit(view(hosts: ["img.example.com"], at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        source.resumeImages()
        await waitUntil { source.imageRequests.count == 2 }
        source.imageAnswers = [:]
        source.holdsImages = false
        source.resumeImages()
        await waitUntil { if case .loaded = model.shownImage(entry) { true } else { false } }
        await model.stop()
    }

    @Test func aFewImagesLoadAtATimeAndOnesScrolledPastAreNeverAsked() async {
        let source = Source()
        source.holdsImages = true
        let (model, _) = await started(hosts: ["img.example.com"], source)
        let entries = (0..<10).map { model.imageEntry(URL(string: "https://img.example.com/\($0).png")!) }
        let shown = UUID()
        for entry in entries { model.setImage(entry, visible: true, in: shown) }
        await waitUntil { source.heldImages.count == 4 }
        for _ in 0..<20 { await Task.yield() }
        #expect(source.imageRequests.count == 4)
        #expect(entries.allSatisfy { model.shownImage($0) == .loading })
        // Two of the waiting ones scroll away; one of them comes back later.
        for entry in entries[4..<6] { model.setImage(entry, visible: false, in: shown) }
        source.holdsImages = false
        source.resumeImages()
        await waitUntil { entries[6...].allSatisfy { if case .loaded = model.shownImage($0) { true } else { false } } }
        #expect(source.imageRequests.count == 8)
        model.setImage(entries[4], visible: true, in: shown)
        await waitUntil { if case .loaded = model.shownImage(entries[4]) { true } else { false } }
        #expect(!source.imageRequests.contains(entries[5].url.absoluteString))
        await model.stop()
    }

    @Test func aDroppedLinkIsAskedAgainOnTheNextOne() async {
        let source = Source()
        source.imageAnswers[Self.shot.absoluteString] = .failure(ClientError.connectionClosed)
        let (model, _) = await started(hosts: ["img.example.com"], source)
        let entry = model.imageEntry(Self.shot)
        model.setImage(entry, visible: true, in: UUID())
        await waitUntil { entry.load == .waiting }
        #expect(model.shownImage(entry) == .loading)
        source.imageAnswers = [:]
        source.linkGeneration += 1
        await waitUntil { if case .loaded = model.shownImage(entry) { true } else { false } }
        await model.stop()
    }

    @Test func pastTheLimitTheLongestUnseenDataGoesAndComesBackWhenShown() async {
        let source = Source()
        let big = Data(count: PanelTabModel.maxImageBytes / 2)
        let urls = (0..<4).map { URL(string: "https://img.example.com/\($0).png")! }
        for url in urls { source.imageAnswers[url.absoluteString] = .success(PanelImage(state: .loaded, data: big)) }
        let (model, _) = await started(hosts: ["img.example.com"], source)
        let entries = urls.map(model.imageEntry)
        let shown = UUID()
        for (index, entry) in entries.enumerated() {
            model.setImage(entry, visible: true, in: shown)
            await waitUntil { entry.load == .loaded(big) }
            // The first stays on screen.
            if index > 0 { model.setImage(entry, visible: false, in: shown) }
        }
        #expect(entries.map { $0.load == .loaded(big) } == [true, false, false, true])
        model.setImage(entries[1], visible: true, in: shown)
        await waitUntil { entries[1].load == .loaded(big) }
        #expect(source.imageRequests.count == 5)
        await model.stop()
    }
}
