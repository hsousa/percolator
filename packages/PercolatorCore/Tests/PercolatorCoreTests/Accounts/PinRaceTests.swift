import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A first prompt racing `setSessionAccount` on the same session: whichever wins, the launch runs under the session's final
/// pin. Both take the session's operation guard, so the loser either fails with `sessionBusy` or (setAccount after the
/// prompt recorded its conversation) with `accountLocked`.
@Suite(.timeLimit(.minutes(3))) struct PinRaceTests {
    private enum Outcome: Sendable {
        case prompt(Result<Void, ProtocolError>)
        case setAccount(Result<Session, ProtocolError>)
    }

    @Test(.timeLimit(.minutes(3)))
    func aFirstPromptAndARepinNeverDisagree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // No config `CLAUDE_CONFIG_DIR`, which would override the account's.
        let json = #"{"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)"}}"#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let work = try await f.accounts.create(label: "Work")
        let home = try await f.accounts.create(label: "Home")
        let project = try await f.manager.addProject(path: f.repo.path)
        let manager = f.manager

        var launched = 0
        var queued = false
        var seen: Set<String> = []
        for iteration in 0 ..< 25 {
            let session = try await f.manager.createSession(
                SessionCreateParams(projectID: project.id, name: "race-\(iteration)", workspace: .root, accountID: work.id)
            ).session
            let agent = session.agents[0].id
            if !queued { try f.fake.enqueue(FakeLine.textTurn(reply: "Hi")); queued = true }

            var promptResult: Result<Void, ProtocolError>?
            var setResult: Result<Session, ProtocolError>?
            await withTaskGroup(of: Outcome.self) { group in
                group.addTask {
                    do {
                        try await manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
                        return .prompt(.success(()))
                    } catch let error as ProtocolError { return .prompt(.failure(error)) } catch {
                        return .prompt(.failure(ProtocolError(code: .internalError, message: "\(error)")))
                    }
                }
                group.addTask {
                    do {
                        return .setAccount(.success(try await manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: home.id))))
                    } catch let error as ProtocolError { return .setAccount(.failure(error)) } catch {
                        return .setAccount(.failure(ProtocolError(code: .internalError, message: "\(error)")))
                    }
                }
                for await outcome in group {
                    switch outcome {
                    case let .prompt(result): promptResult = result
                    case let .setAccount(result): setResult = result
                    }
                }
            }

            let stored = try #require(await f.store.session(session.id))
            let finalPin = try #require(stored.agents[0].accountID)
            switch try #require(setResult) {
            case .success:
                #expect(finalPin == home.id)
            case let .failure(error):
                #expect(finalPin == work.id)
                #expect([.accountLocked, .sessionBusy].contains(error.code), "setAccount: \(error.code)")
                // Locked only because the prompt got there first and recorded its conversation.
                if error.code == .accountLocked {
                    #expect(stored.agents[0].conversationID != nil)
                    if case .failure = promptResult { Issue.record("accountLocked without a prompt") }
                }
            }
            switch try #require(promptResult) {
            case .success:
                launched += 1
                queued = false
                let expected = launched
                #expect(await TerminalProbe.eventually { f.fake.launchEnvironments().count >= expected })
                let environment = try #require(f.fake.launchEnvironments().last)
                #expect(environment[AccountEnvironment.configVariable] == (await f.accounts.configDirectory(finalPin)).path)
                #expect(environment[AccountEnvironment.credentialVariable] == (await f.accounts.credentialDirectory(finalPin)).path)
                #expect(stored.agents[0].conversationID != nil)
                await f.agents.stop([agent])
                seen.insert(finalPin == home.id ? "repinned-then-prompted" : "prompted-then-locked")
            case let .failure(error):
                #expect(error.code == .sessionBusy, "prompt: \(error.code)")
                #expect(stored.agents[0].conversationID == nil)
                seen.insert("prompt-busy")
            }
        }
        #expect(f.fake.launchEnvironments().count == launched)
        #expect(!seen.isEmpty)
    }
}
