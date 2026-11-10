import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor
@Suite(.timeLimit(.minutes(1))) struct HostSettingEditorTests {
    private final class Recorder: @unchecked Sendable {
        var keys: [String] = []
        var values: [HostSettingValue] = []
        var failure: (any Error)?
    }

    @MainActor private final class WritingProbe {
        var editor: HostSettingEditor?
        var during: Bool?
        var fail = false
    }

    private func editor(_ recorder: Recorder) -> HostSettingEditor {
        HostSettingEditor { key, value in
            recorder.keys.append(key)
            recorder.values.append(value)
            if let failure = recorder.failure { throw failure }
        }
    }

    @Test func successWritesTheKeyAndLeavesAnExistingErrorAlone() async {
        let recorder = Recorder()
        let editor = editor(recorder)
        editor.errorMessage = "old"
        await editor.set(BuildQueuePaneModel.budgetKey("xcode"), .int(8), readOnly: false)
        #expect(recorder.keys == ["xcslot.pool.xcode.budget"])
        #expect(recorder.values == [.int(8)])
        #expect(editor.errorMessage == "old")
        #expect(editor.refreshToken == 0)
        // The alert's OK clears it.
        editor.errorMessage = nil
        #expect(editor.errorMessage == nil)
    }

    @Test func failureShowsTheUserMessageAndRefreshesTheControls() async {
        let recorder = Recorder()
        let error = ProtocolError(code: .invalidRequest, message: "budget 99 is outside 1...64")
        recorder.failure = error
        let editor = editor(recorder)
        await editor.set(BuildQueuePaneModel.shimsKey, .bool(false), readOnly: false)
        #expect(editor.errorMessage == ErrorMessage.text(for: error))
        #expect(editor.errorMessage?.isEmpty == false)
        #expect(editor.refreshToken == 1)
        // A later success leaves the unread alert alone.
        recorder.failure = nil
        await editor.set(BuildQueuePaneModel.shimsKey, .bool(true), readOnly: false)
        #expect(editor.errorMessage?.isEmpty == false)
        #expect(recorder.keys.count == 2)
    }

    @Test func readOnlyNeverWritesAndSnapsTheControlsBack() async {
        let recorder = Recorder()
        let editor = editor(recorder)
        await editor.set(BuildQueuePaneModel.shimsKey, .bool(false), readOnly: true)
        #expect(recorder.keys.isEmpty)
        #expect(editor.errorMessage == nil)
        #expect(editor.refreshToken == 1)
    }

    @Test func setReportsWhetherTheHostTookTheWrite() async {
        let recorder = Recorder()
        let editor = editor(recorder)
        #expect(await editor.set(HostSettingKey.autoNameEnabled, .bool(false), readOnly: false))
        recorder.failure = ProtocolError(code: .invalidRequest, message: "no")
        #expect(await !editor.set(HostSettingKey.autoNameEnabled, .bool(true), readOnly: false))
        #expect(await !editor.set(HostSettingKey.autoNameEnabled, .bool(true), readOnly: true))
    }

    @Test func isWritingIsTrueOnlyWhileTheWriterRuns() async {
        let probe = WritingProbe()
        let editor = HostSettingEditor { _, _ in
            probe.during = probe.editor?.isWriting
            if probe.fail { throw ProtocolError(code: .invalidRequest, message: "no") }
        }
        probe.editor = editor
        #expect(!editor.isWriting)
        await editor.set(HostSettingKey.autoNameEnabled, .bool(false), readOnly: false)
        #expect(probe.during == true)
        #expect(!editor.isWriting)
        probe.fail = true
        probe.during = nil
        await editor.set(HostSettingKey.autoNameEnabled, .bool(false), readOnly: false)
        #expect(probe.during == true)
        #expect(!editor.isWriting)
        // A read-only attempt never writes.
        probe.during = nil
        await editor.set(HostSettingKey.autoNameEnabled, .bool(false), readOnly: true)
        #expect(probe.during == nil)
    }

    @Test func aRefusalThatKeepsTheDraftDoesNotRefreshTheControls() {
        let editor = editor(Recorder())
        editor.refuse("Too long", resetControls: false)
        #expect(editor.errorMessage == "Too long")
        #expect(editor.refreshToken == 0)
    }

    @Test func aClientRefusalShowsItsMessageAndRefreshesTheControls() {
        let editor = editor(Recorder())
        editor.refuse("Too long")
        #expect(editor.errorMessage == "Too long")
        #expect(editor.refreshToken == 1)
    }
}
