import Testing
@testable import PercolatorProtocol

/// The signpost names `scripts/perf.sh`, the perf UI tests and `docs/internals/perf.md` match on (#626): a rename here is
/// a change to all of them.
@Suite(.timeLimit(.minutes(1))) struct PerfNamesTests {
    @Test func subsystemAndCategoriesArePinned() {
        #expect(Perf.subsystem == "dev.percolator.perf")
        #expect([Perf.Category.client, Perf.Category.transcript, Perf.Category.daemon] == ["client", "transcript", "daemon"])
    }

    @Test func namesArePinned() {
        let names: [StaticString] = [
            Perf.Name.eventApply, Perf.Name.agentPublish, Perf.Name.sceneStatePersist, Perf.Name.sessionSwitch,
            Perf.Name.switchSurfaceBody, Perf.Name.switchTranscriptMake, Perf.Name.switchTranscriptFill,
            Perf.Name.terminalDeliver, Perf.Name.terminalParse, Perf.Name.terminalReattach, Perf.Name.viewBody,
            Perf.Name.transcriptRows, Perf.Name.transcriptUpdate, Perf.Name.transcriptMeasure, Perf.Name.markdownParse,
            Perf.Name.request, Perf.Name.stateWrite, Perf.Name.sessionUpserted, Perf.Name.gitSpawn, Perf.Name.agentFrame,
            Perf.Name.agentSend, Perf.Name.agentSubscribe, Perf.Name.historyRebuild,
        ]
        #expect(names.map { "\($0)" } == [
            "store.apply", "agent.publish", "scene.persist", "session.switch",
            "switch.surface.body", "switch.transcript.make", "switch.transcript.fill",
            "terminal.deliver", "terminal.parse", "terminal.reattach", "view.body",
            "transcript.rows", "transcript.update", "transcript.measure", "markdown.parse",
            "request", "state.write", "session.upserted", "git.spawn", "agent.frame",
            "agent.send", "agent.subscribe", "history.rebuild",
        ])
    }

    @Test func signpostersAreUsableWhileNothingRecords() {
        for signposter in [Perf.client, Perf.transcript, Perf.daemon] {
            let state = signposter.beginInterval(Perf.Name.request, id: signposter.makeSignpostID())
            signposter.endInterval(Perf.Name.request, state)
            signposter.emitEvent(Perf.Name.agentFrame)
        }
    }
}
