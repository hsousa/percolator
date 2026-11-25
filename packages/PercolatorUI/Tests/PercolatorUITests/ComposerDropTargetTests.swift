import AppKit
import PercolatorClient
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import PercolatorUI

@MainActor func dropTestBoard() -> NSPasteboard {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("percolator-test-\(UUID().uuidString)"))
    pasteboard.clearContents()
    return pasteboard
}

/// Which drags the composer takes (#130): files and image bytes attach, anything else stays the field's.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentDropItemsTests {
    @Test func aFinderDragAttachesItsFilesNotTheirNames() {
        let pasteboard = dropTestBoard()
        defer { pasteboard.releaseGlobally() }
        let first = URL(fileURLWithPath: "/tmp/a.txt"), second = URL(fileURLWithPath: "/tmp/b.png")
        pasteboard.writeObjects([first as NSURL, second as NSURL])
        pasteboard.setString("a.txt", forType: .string)
        #expect(AttachmentDropItem.kind(on: pasteboard) == .files)
        #expect(AttachmentDropItem.dropped(on: pasteboard) == .init(items: [.file(first), .file(second)], skippedFolders: false))
    }

    @Test func foldersAndBundlesAreLeftOut() throws {
        let pasteboard = dropTestBoard()
        defer { pasteboard.releaseGlobally() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "drop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.txt")
        try Data("a".utf8).write(to: file)
        let bundle = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        pasteboard.writeObjects([folder as NSURL, file as NSURL, bundle as NSURL])
        let dropped = AttachmentDropItem.dropped(on: pasteboard)
        #expect(dropped.items == [.file(file)])
        #expect(dropped.skippedFolders)
    }

    @Test func imageBytesAttachWithTheirURLText() {
        let pasteboard = dropTestBoard()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(Data([1]), forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier))
        item.setString("https://example.com/cat.jpg", forType: .string)
        pasteboard.writeObjects([item])
        #expect(AttachmentDropItem.kind(on: pasteboard) == .images)
        #expect(AttachmentDropItem.dropped(on: pasteboard).items == [.image(Data([1]))])
    }

    /// A browser's image drag: the image first, then its link and an rtfd of it.
    @Test func aBrowserImageDragWithRichTextAfterTheImageIsTaken() {
        let pasteboard = dropTestBoard()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(Data([2]), forType: .png)
        item.setString("https://example.com/cat.png", forType: .URL)
        item.setData(Data([3]), forType: NSPasteboard.PasteboardType(UTType.flatRTFD.identifier))
        pasteboard.writeObjects([item])
        #expect(AttachmentDropItem.kind(on: pasteboard) == .images)
        #expect(AttachmentDropItem.dropped(on: pasteboard).items == [.image(Data([2]))])
    }

    @Test func registeredImageTypesCoverWhatAppKitReadsButDocuments() {
        let types = Set(AttachmentDropItem.imageTypes.map(\.rawValue))
        #expect(types.isSuperset(of: [UTType.png.identifier, UTType.tiff.identifier, UTType.jpeg.identifier, UTType.bmp.identifier]))
        #expect(!types.contains(UTType.pdf.identifier))
    }

    @Test func plainTextAndWebLinksStayTheFields() {
        let pasteboard = dropTestBoard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([URL(string: "https://example.com")! as NSURL])
        pasteboard.setString("hello", forType: .string)
        #expect(AttachmentDropItem.kind(on: pasteboard) == .none)
        #expect(AttachmentDropItem.dropped(on: pasteboard).items.isEmpty)
    }

    @Test func richTextWithAPictureOfItselfStaysTheFields() {
        let pasteboard = dropTestBoard()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(Data([1]), forType: .rtf)
        item.setData(Data([2]), forType: .tiff)
        pasteboard.writeObjects([item])
        #expect(AttachmentDropItem.kind(on: pasteboard) == .none)
    }

    @Test func theOperationFollowsTheSourceMask() {
        #expect(ComposerDropTarget.DropView.operation(for: .every) == .copy)
        #expect(ComposerDropTarget.DropView.operation(for: [.generic, .move]) == .generic)
        #expect(ComposerDropTarget.DropView.operation(for: .move) == [])
    }
}

/// A drag as AppKit hands it to a destination: a pasteboard, the pointer (window coordinates) and the source's mask.
@MainActor final class StubDraggingInfo: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation
    weak var window: NSWindow?

    init(_ pasteboard: NSPasteboard, at location: NSPoint, mask: NSDragOperation = .every, window: NSWindow? = nil) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingSourceOperationMask = mask
        self.window = window
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
}

/// A view under the drop target that takes drags itself (stands in for the field's editor) and records what it got.
final class RecordingDestination: NSView {
    var calls: [String] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.rtf, .tiff])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { calls.append("entered"); return .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { calls.append("updated"); return .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { calls.append("exited") }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { calls.append("prepare"); return true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { calls.append("perform"); return true }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { calls.append("conclude") }
    override func draggingEnded(_ sender: NSDraggingInfo) { calls.append("ended") }
}

/// The drop view's state machine, driven as AppKit drives a destination.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerDropViewTests {
    final class Recorder {
        var ring: [Bool] = []
        var drops: [AttachmentDropItem.Dropped] = []
    }

    /// A 200×100 window: the drop view over all of it, a recording destination over its right half (x ≥ 100).
    static func make() -> (NSWindow, ComposerDropTarget.DropView, RecordingDestination, Recorder) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = content
        let below = RecordingDestination(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        content.addSubview(below)
        let drop = ComposerDropTarget.DropView(frame: content.bounds)
        content.addSubview(drop)
        let recorder = Recorder()
        drop.onTargeted = { recorder.ring.append($0) }
        drop.onDrop = { recorder.drops.append($0) }
        return (window, drop, below, recorder)
    }

    static func files(_ urls: [URL]) -> NSPasteboard {
        let pasteboard = dropTestBoard()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        return pasteboard
    }

    @Test func aFileDragAttachesInOrderAndTheRingComesAndGoes() {
        let (window, drop, below, recorder) = Self.make()
        defer { window.close() }
        let first = URL(fileURLWithPath: "/tmp/a.txt"), second = URL(fileURLWithPath: "/tmp/b.png")
        let pasteboard = Self.files([first, second])
        defer { pasteboard.releaseGlobally() }
        let info = StubDraggingInfo(pasteboard, at: NSPoint(x: 150, y: 50), window: window)
        #expect(drop.draggingEntered(info) == .copy)
        #expect(drop.draggingUpdated(info) == .copy)
        #expect(drop.prepareForDragOperation(info))
        #expect(drop.performDragOperation(info))
        drop.concludeDragOperation(info)
        drop.draggingEnded(info)
        #expect(recorder.drops == [.init(items: [.file(first), .file(second)], skippedFolders: false)])
        #expect(recorder.ring.first == true)
        #expect(recorder.ring.last == false)
        #expect(below.calls.isEmpty)
    }

    @Test func aMoveOnlySourceGetsGenericOrNothing() {
        let (window, drop, _, _) = Self.make()
        defer { window.close() }
        let pasteboard = Self.files([URL(fileURLWithPath: "/tmp/a.txt")])
        defer { pasteboard.releaseGlobally() }
        #expect(drop.draggingEntered(StubDraggingInfo(pasteboard, at: NSPoint(x: 50, y: 50), mask: .move)) == [])
        #expect(drop.draggingEntered(StubDraggingInfo(pasteboard, at: NSPoint(x: 50, y: 50), mask: .generic)) == .generic)
    }

    @Test func aDisabledComposerTakesNoFileDragAndNeverRings() {
        let (window, drop, below, recorder) = Self.make()
        defer { window.close() }
        drop.isEnabled = false
        let pasteboard = Self.files([URL(fileURLWithPath: "/tmp/a.txt")])
        defer { pasteboard.releaseGlobally() }
        let info = StubDraggingInfo(pasteboard, at: NSPoint(x: 150, y: 50), window: window)
        #expect(drop.draggingEntered(info) == [])
        #expect(drop.draggingUpdated(info) == [])
        #expect(!drop.prepareForDragOperation(info))
        #expect(!drop.performDragOperation(info))
        drop.draggingEnded(info)
        #expect(recorder.ring.isEmpty)
        #expect(recorder.drops.isEmpty)
        #expect(below.calls.isEmpty) // the field never gets a file drag to insert as a path
    }

    @Test func aDragOfOnlyFoldersAttachesNothingButSaysSo() throws {
        let (window, drop, _, recorder) = Self.make()
        defer { window.close() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "drop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pasteboard = Self.files([folder])
        defer { pasteboard.releaseGlobally() }
        let info = StubDraggingInfo(pasteboard, at: NSPoint(x: 50, y: 50), window: window)
        #expect(drop.draggingEntered(info) == .copy)
        #expect(!drop.performDragOperation(info))
        #expect(recorder.drops == [.init(items: [], skippedFolders: true)])
    }

    /// Rich text with a picture of itself isn't the composer's: over the padding nothing takes it, over the field the
    /// field's destination does (found again as the pointer moves), and leaving it tells that destination.
    @Test func aDeclinedDragFollowsThePointerToTheViewBelow() {
        let (window, drop, below, recorder) = Self.make()
        defer { window.close() }
        let pasteboard = dropTestBoard()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(Data([1]), forType: .rtf)
        item.setData(Data([2]), forType: .tiff)
        pasteboard.writeObjects([item])
        let info = StubDraggingInfo(pasteboard, at: NSPoint(x: 50, y: 50), window: window)
        #expect(drop.draggingEntered(info) == [])
        info.draggingLocation = NSPoint(x: 150, y: 50)
        #expect(drop.draggingUpdated(info) == .copy)
        #expect(drop.draggingUpdated(info) == .copy)
        info.draggingLocation = NSPoint(x: 50, y: 50)
        #expect(drop.draggingUpdated(info) == [])
        info.draggingLocation = NSPoint(x: 150, y: 50)
        _ = drop.draggingUpdated(info)
        #expect(drop.prepareForDragOperation(info))
        #expect(drop.performDragOperation(info))
        drop.concludeDragOperation(info)
        drop.draggingEnded(info)
        #expect(below.calls == ["entered", "updated", "exited", "entered", "prepare", "perform", "conclude", "ended"])
        #expect(recorder.ring.isEmpty)
        #expect(recorder.drops.isEmpty)
    }

    @Test func exitAndEndTurnTheRingOff() {
        let (window, drop, _, recorder) = Self.make()
        defer { window.close() }
        let pasteboard = Self.files([URL(fileURLWithPath: "/tmp/a.txt")])
        defer { pasteboard.releaseGlobally() }
        let info = StubDraggingInfo(pasteboard, at: NSPoint(x: 50, y: 50), window: window)
        _ = drop.draggingEntered(info)
        drop.draggingExited(info)
        #expect(recorder.ring == [true, false])
        _ = drop.draggingEntered(info)
        drop.draggingEnded(info)
        #expect(recorder.ring == [true, false, true, false])
        #expect(recorder.drops.isEmpty)
    }
}

/// The composer's chip field under the drop target, as `Composer` lays them out: AppKit's own drag lookup gives file
/// drags to the drop target over the text, plain-text drags (and chip moves) to the field, and clicks still reach it.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerDropTargetTests {
    struct Stand: View {
        @State var text = "hello world, some text to drop on"
        @State var selection = ComposerSelection(range: 0..<0)
        @State var focused = false
        var body: some View {
            VStack {
                ComposerTextView(
                    text: $text, selection: $selection, placeholder: "Message", isDisabled: false, chipStyles: [:],
                    focus: $focused, onSubmit: {}, onKey: { _ in false })
            }
            .padding(20)
            .overlay {
                ComposerDropTarget(isEnabled: true) { _ in } onDrop: { _ in }.allowsHitTesting(false)
            }
            .onAppear { focused = true }
        }
    }

    static let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    static let legacyString = NSPasteboard.PasteboardType("NSStringPboardType")
    nonisolated static let lookupSelector = Selector(("_hitTest:dragTypes:"))
    nonisolated static let hasLookup = NSView.instancesRespond(to: lookupSelector)

    /// AppKit's drag destination lookup (what the window asks while a drag moves): the frontmost view at `point` (window
    /// coordinates) registered for one of `types`. Private: the signature is its ObjC type encoding
    /// (`@32@0:8^{CGPoint=dd}16@24`: id self, SEL, CGPoint *, NSSet * → id); the suite is skipped when AppKit lacks it.
    static func dragDestination(in window: NSWindow, at point: NSPoint, types: [NSPasteboard.PasteboardType]) throws -> NSView? {
        let frame = try #require(window.contentView?.superview)
        typealias Lookup = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSPoint>, NSSet) -> AnyObject?
        let lookup = unsafeBitCast(frame.method(for: lookupSelector), to: Lookup.self)
        var location = point
        return lookup(frame, lookupSelector, &location, NSSet(array: types.map(\.rawValue))) as? NSView
    }

    @Test(.enabled(if: ComposerDropTargetTests.hasLookup, "AppKit has no _hitTest:dragTypes:"))
    func fileDragsOverTheTextGoToTheComposerAndTextDragsToTheField() async throws {
        let host = NSHostingView(rootView: Stand().frame(width: 400, height: 100))
        let window = TestWindow(width: 400, height: 100)
        window.contentView = host
        window.showKey()
        defer { window.close() }
        _ = await waitUntil { window.firstResponder is ComposerNSTextView }
        let editor = try #require(window.firstResponder as? ComposerNSTextView)
        // The field would take a file drop itself (and insert the path): what made the drop target necessary.
        #expect(editor.registeredDraggedTypes.contains(Self.filenames) || editor.registeredDraggedTypes.contains(.fileURL))
        // A workspace tab drag promises a file too: the field must not be registered for one.
        let promises = NSFilePromiseReceiver.readableDraggedTypes + ["Apple files promise pasteboard type", "NSPromiseContentsPboardType"]
        #expect(Set(editor.registeredDraggedTypes.map(\.rawValue)).isDisjoint(with: promises))
        let overText = editor.convert(NSPoint(x: 20, y: editor.bounds.midY), to: nil)

        let fileDrag = try Self.dragDestination(in: window, at: overText, types: [.fileURL, Self.filenames, .string, Self.legacyString])
        #expect(fileDrag is ComposerDropTarget.DropView)
        let imageDrag = try Self.dragDestination(in: window, at: overText, types: [.png])
        #expect(imageDrag is ComposerDropTarget.DropView)
        let textDrag = try Self.dragDestination(in: window, at: overText, types: [.string, Self.legacyString])
        #expect(textDrag === editor)

        // Clicks reach the field, and a drag the composer doesn't take goes on to the field's editor.
        let content = try #require(window.contentView)
        #expect(content.hitTest(content.superview?.convert(overText, from: nil) ?? overText) === editor)
        let dropView = try #require(fileDrag as? ComposerDropTarget.DropView)
        #expect(dropView.destinationBelow(overText) as? NSTextView === editor)
    }
}
