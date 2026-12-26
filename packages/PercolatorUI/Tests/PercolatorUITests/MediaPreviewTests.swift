#if os(macOS)
import AVFoundation
import AVKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1572: a media preview plays a host's file through ranged reads, with a real `AVPlayer`.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MediaPreviewTests {
    static let key = FilePreviewKey(session: SessionID(host: HostID(rawValue: "h"), local: "s"), path: "clip.wav")

    /// A host holding one file; counts what is read.
    final class Host: FilePreviewSource, @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Data
        private var version = 1
        private var type: String
        private var _bytesRead = 0
        private var _rangeCalls = 0
        private var _refusal: ProtocolError?
        private let changes = AsyncStream.makeStream(of: FileChange.self)

        init(_ bytes: Data, type: String) { (self.bytes, self.type) = (bytes, type) }

        var bytesRead: Int { lock.withLock { _bytesRead } }
        var rangeCalls: Int { lock.withLock { _rangeCalls } }

        /// Every ranged read's answer while set.
        var refusal: ProtocolError? {
            get { lock.withLock { _refusal } }
            set { lock.withLock { _refusal = newValue } }
        }

        func replace(_ new: Data) {
            lock.withLock {
                bytes = new
                version += 1
            }
            changes.continuation.yield(.modified)
        }

        func follow(file path: String, in session: SessionID) async throws -> AsyncStream<FileChange> { changes.stream }
        func unwatch(file path: String, in session: SessionID) async throws {}
        func readFile(session: SessionID, path: String) async throws -> FileContent {
            lock.withLock { .media(type: type, size: Int64(bytes.count), version: "\(version)") }
        }
        func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
            try lock.withLock {
                if let refused = _refusal { throw refused }
                let data = Data(bytes[min(offset, bytes.count) ..< min(bytes.count, offset + length)])
                _bytesRead += data.count
                _rangeCalls += 1
                return FileChunk(data: data, total: Int64(bytes.count), version: "\(version)")
            }
        }
    }

    /// `seconds` of silence: 16-bit mono PCM at 8 kHz.
    static func wav(seconds: Int) -> Data {
        let count = UInt32(seconds * 16_000)
        var data = Data()
        func text(_ value: String) { data.append(Data(value.utf8)) }
        func number(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); number(36 + count); text("WAVEfmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(8000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16)); text("data"); number(count)
        data.append(Data(count: Int(count)))
        return data
    }

    private func preview(_ host: Host, path: String = "clip.wav") -> FilePreviewSession {
        FilePreviewSession(key: FilePreviewKey(session: Self.key.session, path: path), source: { host })
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    private func reader(_ preview: FilePreviewSession) throws -> MediaFileReader {
        guard case .media(let file)? = preview.content else { throw ClientError.unexpectedResponse }
        return preview.mediaReader(for: file)
    }

    @Test func aFileIsReadyWithoutPlayingAndStopsWithItsView() async throws {
        let host = Host(Self.wav(seconds: 5), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        let hosting = NSHostingView(rootView: AnyView(FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil)
        ).frame(width: 600, height: 400)))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        #expect(await waitFor {
            hosting.layoutSubtreeIfNeeded()
            return self.views(AVPlayerView.self, in: hosting).first?.player?.currentItem?.status == .readyToPlay
        })
        let player = try #require(views(AVPlayerView.self, in: hosting).first?.player)
        #expect(player.rate == 0)
        #expect(player.currentItem?.duration.seconds == 5)
        hosting.rootView = AnyView(EmptyView())
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return player.currentItem == nil })
        await preview.stop()
    }

    @Test func aSeekReadsOnlyAroundItsTarget() async throws {
        // About 230 MB: AVFoundation reads some 32 MB ahead of the start and of the target, then cancels.
        let bytes = Self.wav(seconds: 14_400)
        let host = Host(bytes, type: "audio/wav")
        let preview = preview(host)
        preview.start()
        #expect(await waitFor { preview.content != nil })
        let model = MediaPreviewModel()
        await model.show(try reader(preview), name: "clip.wav")
        #expect(await waitFor { model.player.currentItem?.status == .readyToPlay })
        await model.player.seek(to: CMTime(seconds: 12_000, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        #expect(model.player.currentTime().seconds == 12_000)
        #expect(host.bytesRead < bytes.count / 2, "read \(host.bytesRead) of \(bytes.count)")
        model.stop()
        await preview.stop()
    }

    @Test func aChangedFileReloadsAtItsTime() async throws {
        let host = Host(Self.wav(seconds: 10), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        #expect(await waitFor { preview.content != nil })
        let model = MediaPreviewModel()
        await model.show(try reader(preview), name: "clip.wav")
        let first = model.player.currentItem
        await model.player.seek(to: CMTime(seconds: 4, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        // The same file again replaces nothing.
        await model.show(try reader(preview), name: "clip.wav")
        #expect(model.player.currentItem === first)
        host.replace(Self.wav(seconds: 20))
        #expect(await waitFor { preview.revision == 2 })
        await model.show(try reader(preview), name: "clip.wav")
        #expect(model.player.currentItem !== first)
        #expect(await waitFor { model.player.currentItem?.status == .readyToPlay })
        #expect(model.player.currentItem?.duration.seconds == 20)
        #expect(abs(model.player.currentTime().seconds - 4) < 0.1)
        #expect(model.player.rate == 0)
        model.stop()
        await preview.stop()
    }

    /// The player outruns the follow: a read that meets another version asks for it, and it opens where the old one was.
    @Test func aFileChangedUnderThePlayerKeepsItsTime() async throws {
        let host = Host(Self.wav(seconds: 14_400), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        #expect(await waitFor { preview.content != nil })
        let model = MediaPreviewModel()
        var asked = 0
        model.onChanged = {
            asked += 1
            return await preview.rereadMedia(after: $0)
        }
        await model.show(try reader(preview), name: "clip.wav")
        #expect(await waitFor { model.player.currentItem?.status == .readyToPlay })
        host.replace(Self.wav(seconds: 14_401))
        model.player.seek(to: CMTime(seconds: 12_000, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        model.player.play()
        #expect(await waitFor { asked > 0 })
        #expect(!model.isUnplayable)
        #expect(await waitFor { preview.revision >= 2 })
        await model.show(try reader(preview), name: "clip.wav")
        #expect(!model.isUnplayable)
        #expect(await waitFor { model.player.currentItem?.status == .readyToPlay })
        #expect(abs(model.player.currentTime().seconds - 12_000) < 5, "at \(model.player.currentTime().seconds)")
        #expect(model.player.rate == 1, "it was playing")
        model.stop()
        await preview.stop()
    }

    /// A refused read (the file is gone) says so instead of stalling; Retry opens it where it was.
    @Test func aRefusedReadIsUnplayableAndRetryKeepsItsTime() async throws {
        let host = Host(Self.wav(seconds: 14_400), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        #expect(await waitFor { preview.content != nil })
        let model = MediaPreviewModel()
        await model.show(try reader(preview), name: "clip.wav")
        #expect(await waitFor { model.player.currentItem?.status == .readyToPlay })
        host.refusal = ProtocolError(code: .notFound, message: "gone")
        model.player.seek(to: CMTime(seconds: 12_000, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        #expect(await waitFor { model.isUnplayable })
        #expect(model.player.currentItem == nil)
        host.refusal = nil
        await model.retry(try reader(preview), name: "clip.wav")
        #expect(!model.isUnplayable)
        #expect(abs(model.player.currentTime().seconds - 12_000) < 5, "at \(model.player.currentTime().seconds)")
        #expect(model.player.rate == 0)
        model.stop()
        await preview.stop()
    }

    @Test func aBrokenFileDrawsItsPlaceholder() async {
        let host = Host(Data([0x1A, 0x45, 0xDF, 0xA3]) + Data(count: 4096), type: "video/x-matroska")
        let preview = preview(host, path: "clip.mkv")
        preview.start()
        let hosting = NSHostingView(rootView: FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil)
        ).frame(width: 600, height: 400))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return host.rangeCalls > 0 })
        // Tried once: the placeholder coming in must not start the load again.
        #expect(await staysFalse(for: .seconds(1)) { hosting.layoutSubtreeIfNeeded(); return host.rangeCalls > 20 })
        #expect(views(AVPlayerView.self, in: hosting).first?.player?.currentItem == nil)
        await preview.stop()
    }

    /// In the real view: the placeholder replacing the player keeps the time for the next version.
    @Test func aFailedFileGoesOnWhereItWasInItsView() async throws {
        let host = Host(Self.wav(seconds: 14_400), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        let hosting = NSHostingView(rootView: FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil)
        ).frame(width: 600, height: 400))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        #expect(await waitFor {
            hosting.layoutSubtreeIfNeeded()
            return self.views(AVPlayerView.self, in: hosting).first?.player?.currentItem?.status == .readyToPlay
        })
        let player = try #require(views(AVPlayerView.self, in: hosting).first?.player)
        host.refusal = ProtocolError(code: .notFound, message: "gone")
        player.seek(to: CMTime(seconds: 12_000, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return player.currentItem == nil })
        host.refusal = nil
        host.replace(Self.wav(seconds: 14_401))
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return player.currentItem?.status == .readyToPlay })
        #expect(await waitFor { abs(player.currentTime().seconds - 12_000) < 5 }, "at \(player.currentTime().seconds)")
        await preview.stop()
    }

    @Test func aPlayerCoveredByTheChangesPauses() async throws {
        let host = Host(Self.wav(seconds: 600), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        #expect(await waitFor { preview.content != nil })
        guard case .media(let file)? = preview.content else { return }
        let hosting = NSHostingView(rootView: MediaPreviewView(preview: preview, file: file, label: "clip.wav", isShown: true))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        #expect(await waitFor {
            hosting.layoutSubtreeIfNeeded()
            return self.views(AVPlayerView.self, in: hosting).first?.player?.currentItem?.status == .readyToPlay
        })
        let player = try #require(views(AVPlayerView.self, in: hosting).first?.player)
        player.play()
        #expect(player.rate == 1)
        hosting.rootView = MediaPreviewView(preview: preview, file: file, label: "clip.wav", isShown: false)
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return player.rate == 0 })
        #expect(player.currentItem != nil)
        await preview.stop()
    }

    /// Two versions in a row, the second before the first loaded: the time and playing on survive both.
    @Test func twoQuickChangesKeepTheTime() async throws {
        let host = Host(Self.wav(seconds: 14_400), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        #expect(await waitFor { preview.content != nil })
        let model = MediaPreviewModel()
        await model.show(try reader(preview), name: "clip.wav")
        await model.player.seek(to: CMTime(seconds: 4000, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        model.player.play()
        host.replace(Self.wav(seconds: 14_401))
        #expect(await waitFor { preview.revision == 2 })
        let second = try reader(preview)
        let first = model.player.currentItem
        let superseded = Task { await model.show(second, name: "clip.wav") }
        // Not only "none": a busy main actor can miss that moment when the second loads quickly.
        #expect(await waitFor { model.player.currentItem == nil || model.player.currentItem !== first })
        superseded.cancel()
        host.replace(Self.wav(seconds: 14_402))
        #expect(await waitFor { preview.revision == 3 })
        await model.show(try reader(preview), name: "clip.wav")
        await superseded.value
        #expect(abs(model.player.currentTime().seconds - 4000) < 10, "at \(model.player.currentTime().seconds)")
        #expect(model.player.rate == 1)
        // Covered by the Changes: silent.
        model.pause()
        #expect(model.player.rate == 0)
        model.stop()
        await preview.stop()
    }

    /// A stale file met while it loads asks for the new one, and says so when none comes.
    @Test func aFileStaleBeforeItLoadedAsksAgain() async throws {
        let host = Host(Self.wav(seconds: 10), type: "audio/wav")
        let preview = preview(host)
        preview.start()
        #expect(await waitFor { preview.content != nil })
        let stale = try reader(preview)
        host.replace(Self.wav(seconds: 20))
        let model = MediaPreviewModel()
        var asked = 0
        var comes = true
        model.onChanged = { _ in
            asked += 1
            return comes
        }
        await model.show(stale, name: "clip.wav")
        #expect(await waitFor { asked == 1 })
        #expect(!model.isUnplayable, "the new version is on its way")
        comes = false
        await model.retry(stale, name: "clip.wav")
        #expect(await waitFor { model.isUnplayable })
        #expect(asked == 2)
        #expect(await waitFor { preview.revision == 2 })
        await model.show(try reader(preview), name: "clip.wav")
        #expect(!model.isUnplayable)
        #expect(model.player.currentItem?.duration.seconds == 20)
        model.stop()
        await preview.stop()
    }

    @Test func anUnplayableFileSaysSoAndRetryTriesAgain() async throws {
        let host = Host(Data([0x1A, 0x45, 0xDF, 0xA3]) + Data(count: 4096), type: "video/x-matroska")
        let preview = preview(host, path: "clip.mkv")
        preview.start()
        #expect(await waitFor { preview.content != nil })
        let model = MediaPreviewModel()
        await model.show(try reader(preview), name: "clip.mkv")
        #expect(await waitFor { model.isUnplayable })
        #expect(model.player.currentItem == nil)
        await model.retry(try reader(preview), name: "clip.mkv")
        #expect(await waitFor { model.isUnplayable })
        await preview.stop()
    }
}
#endif
