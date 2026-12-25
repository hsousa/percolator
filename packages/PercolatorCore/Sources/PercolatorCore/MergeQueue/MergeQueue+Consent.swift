import CryptoKit
import Foundation
import os
import PercolatorProtocol

/// The person's approval (#1591, ADR 0061): where the queue lands and the command that must pass, kept in the project's
/// record. A submission it doesn't cover is an ordinary waiting entry held back (`awaitsConsent`): removable, replaceable,
/// never run. The request the person answers is derived from the oldest one, its id made of exactly the values it shows, so
/// an answer never approves anything else.
extension MergeQueue {
    /// How long a submission may wait for the remote to name its default branch.
    static let submitTimeout: Duration = .seconds(30)

    /// The landing settings (ADR 0063) of each target the queue has to do with. None for one that couldn't be read: nothing
    /// is covered then.
    typealias SettingsByTarget = [MergeQueueTarget: LandingSettings]

    /// What applies now; nil: nothing may run. `commit`: the target's, else the one last fetched. Throws `Halt` when the
    /// settings can't be read: that is no missing approval.
    func approval(_ id: ProjectID, at commit: String? = nil) async throws -> MergeQueueApproval? {
        if let override = host.approvalOverride { return await override(id) }
        guard let target = queues[id]?.record.consent?.target else { return nil }
        let settings: LandingSettings?
        do {
            settings = try await self.settings(id, target, at: commit)
        } catch {
            throw Self.unreadable(target, error)
        }
        return queues[id]?.record.consent.flatMap { $0.target == target ? $0.approval(settings) : nil }
    }

    private static func unreadable(_ target: MergeQueueTarget, _ error: any Error) -> any Error {
        if error is CancellationError || error is Halt { return error }
        let output = (error as? GitError).map { $0.stdout + $0.stderr } ?? String(describing: error)
        return Halt(reason: .internalFailure, message: "Couldn't read the merge queue's settings on \(target.branch)", output: output)
    }

    func settings(_ id: ProjectID, including target: MergeQueueTarget? = nil) async -> SettingsByTarget {
        var settings: SettingsByTarget = [:]
        for target in targets(id).union([target].compactMap(\.self)) {
            do {
                settings[target] = try await self.settings(id, target)
            } catch {
                Self.logger.error("Couldn't read how \(id, privacy: .public) lands: \(String(describing: error), privacy: .public)")
            }
        }
        return settings
    }

    private func targets(_ id: ProjectID) -> Set<MergeQueueTarget> {
        guard host.approvalOverride == nil, let queue = queues[id] else { return [] }
        return Set([queue.record.consent?.target].compactMap(\.self) + queue.entries.filter(\.state.isLive).compactMap(\.target))
    }

    /// With the files of `commit`, else of the target as last fetched (never fetched: without; a run reads it before anything).
    func settings(_ id: ProjectID, _ target: MergeQueueTarget, at commit: String? = nil) async throws -> LandingSettings? {
        guard let project = await manager.store.project(id) else { return nil }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        var tip = commit
        if tip == nil { tip = try await worktrees.fetchedCommit(target, repository: repository) }
        var files: [MergeQueueConfig] = []
        if let tip {
            if let known = landingFiles[id], known.commit == tip {
                files = known.files
            } else {
                files = try await worktrees.landingFiles(at: tip, repository: repository)
                landingFiles[id] = (tip, files)
            }
        }
        return await host.settings(id, files)
    }

    // MARK: Target

    /// Where a submission lands: the approved target while the remote still pushes there, else read anew (the person is then
    /// asked about it).
    func submissionTarget(_ project: Project) async throws -> MergeQueueTarget {
        if let override = host.approvalOverride {
            guard let approval = await override(project.id) else {
                throw ProtocolError(code: .invalidRequest, message: "Landing through the merge queue isn't approved for this project")
            }
            return approval.target
        }
        let record = try loaded(project.id).record
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        if let consent = record.consent, record.pause?.reason != .settings, try await isApproved(consent.target, repository: repository) {
            return consent.target
        }
        return try await resolveTarget(project)
    }

    /// `origin`, or the only remote; its one push URL; the branch it calls its default.
    func resolveTarget(_ project: Project) async throws -> MergeQueueTarget {
        func refuse(_ message: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: message) }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        do {
            let names = try await worktrees.remoteNames(repository: repository)
            guard let remote = names.contains("origin") ? "origin" : names.count == 1 ? names[0] : nil else {
                throw refuse(names.isEmpty
                    ? "\(project.name) has no remote to land on" : "\(project.name) has several remotes and none is called origin")
            }
            let urls = try await worktrees.pushURLs(remote: remote, repository: repository)
            guard urls.count == 1, let url = urls.first else { throw refuse("\(remote) pushes to \(urls.count) places; the merge queue needs exactly one") }
            let named = try? await worktrees.remoteDefaultBranch(remote, repository: repository, timeout: Self.submitTimeout)
            let recorded = await worktrees.recordedDefaultBranch(remote, repository: repository)
            guard let branch = named ?? recorded else { throw refuse("Couldn't tell \(remote)'s default branch") }
            // The person approves what they see.
            guard [remote, url, branch].allSatisfy({ MergeQueueText.isPlain($0) && !$0.contains(where: \.isNewline) }) else {
                throw refuse("The remote's name, URL or branch holds characters that can't be shown")
            }
            return MergeQueueTarget(remote: remote, url: url, branch: branch)
        } catch let error as GitError {
            throw ProtocolError(code: .gitFailed, message: MergeQueueText.line(error.description))
        }
    }

    /// A command as proposed or answered: nil for a blank one.
    static func command(_ text: String?) throws -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        guard text.count <= MergeQueueSubmitParams.maxCommandLength else {
            throw ProtocolError(
                code: .invalidRequest,
                message: "The verify command is longer than \(MergeQueueSubmitParams.maxCommandLength) characters; put it in a script of the repository")
        }
        guard MergeQueueText.isPlain(text) else {
            throw ProtocolError(code: .invalidRequest, message: "The verify command holds control or invisible characters")
        }
        return text
    }

    // MARK: Holding back

    /// Brings every waiting entry in line with the approval and the trusted config as they are now, before anything is
    /// picked to run.
    func refreshConsent(_ id: ProjectID) async {
        guard host.approvalOverride == nil else { return }
        var settings: SettingsByTarget = [:]
        for target in targets(id) {
            do {
                settings[target] = try await self.settings(id, target)
            } catch {
                // Nobody can be asked, nothing can run: said with a pause, or work would wait for nothing. A run under way
                // comes across it itself.
                guard !isStopping, let queue = queues[id], !queue.isRemoving, queue.record.pause == nil, queue.current == nil,
                      queue.entries.contains(where: \.state.isLive), let halt = Self.unreadable(target, error) as? Halt else { return }
                await pause(id, for: halt)
                return
            }
        }
        guard let queue = queues[id], !queue.isRemoving else { return }
        // The project is gone, or approved meanwhile.
        if let target = queue.record.consent?.target, settings[target] == nil { return }
        do {
            var restarts = false
            try change(id) { record, entries in
                // The run under way was started for what applied until now.
                let approval = record.consent.flatMap { $0.approval(settings[$0.target]) }
                if let consent = record.consent, consent.lastApproval != approval {
                    restarts = true
                    Self.takeBack(&entries)
                    if approval == nil {
                        // Nothing is checked without an approval, the target neither.
                        record.checksTarget = false
                        record.failedSession = nil
                    }
                }
                if let approval, let verify = settings[approval.target]?.verify { record.consent?.configured = verify.text }
                for index in entries.indices where entries[index].state == .waiting {
                    entries[index].hold(record.consent, settings)
                }
            }
            if restarts { cancelCurrentRun(id) }
        } catch {
            Self.logger.error("Couldn't check the approval of \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        await notifyRequest(id, settings)
    }

    /// Tells the person of a request once, also over restarts.
    private func notifyRequest(_ id: ProjectID, _ settings: SettingsByTarget) async {
        guard let queue = queues[id], let request = consentRequest(queue, settings), queue.record.notifiedRequest != request.id else { return }
        do {
            try change(id) { record, _ in record.notifiedRequest = request.id }
        } catch {
            return
        }
        await host.consentRequested(id, request)
    }

    // MARK: The request

    /// What the person is asked now: about the oldest entry held back.
    func consentRequest(_ queue: ProjectQueue, _ settings: SettingsByTarget) -> MergeQueueConsentRequest? {
        let held = queue.entries.filter { $0.state == .waiting && $0.awaitsConsent == true }
        guard let entry = held.min(by: { $0.submittedAt < $1.submittedAt }), let asked = Self.asked(entry, queue.record.consent, settings)
        else { return nil }
        let replaces = queue.record.consent.map { consent in
            let settings = settings[consent.target]
            var shown = consent.shown(settings)
            // The person's own command isn't asked about, so it isn't told as gone either.
            if settings?.landed?.isShared == false { shown.landed = nil }
            return shown
        }
        return MergeQueueConsentRequest(
            id: asked.id, destination: asked.target.shown, verify: asked.verify, isConfigured: asked.isConfigured, landed: asked.landed,
            replaces: replaces, sessionID: entry.sessionID, requestedAt: entry.submittedAt)
    }

    /// What a held entry asks the person to approve; `id` is made of exactly these values.
    private struct Asked: Equatable {
        var target: MergeQueueTarget
        /// The config's, the proposed one, else what applied until now.
        var verify: String?
        var isConfigured: Bool
        /// The target branch's own only: the person's needs no approval.
        var landed: String?

        var id: String { MergeQueue.requestID(self) }
    }

    private static func asked(_ entry: MergeQueueEntry, _ consent: MergeQueueStoredConsent?, _ settings: SettingsByTarget) -> Asked? {
        guard let target = entry.target, let settings = settings[target] else { return nil }
        return Asked(
            target: target, verify: settings.verify?.text ?? entry.proposed ?? consent?.configured ?? consent?.verify,
            isConfigured: settings.verify != nil, landed: settings.landed.flatMap { $0.isShared ? $0.text : nil })
    }

    private static func requestID(_ asked: Asked) -> String {
        // Lengths before the parts: no two requests run together into the same text.
        let target = asked.target
        var parts = [
            target.remote, target.url, target.branch, asked.verify == nil ? "none" : "some", asked.verify ?? "", asked.isConfigured ? "config" : "asked",
        ]
        if let landed = asked.landed { parts.append(landed) }
        let text = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The person's answer to `requestID`. Allowed: `verify` (nil: no checks) applies to everything waiting from now on, and
    /// a run under another approval starts over. Denied: the entries it held back return to their sessions.
    func answerConsent(_ params: MergeQueueConsentAnswerParams) async throws {
        let id = params.projectID
        let settings = await settings(id)
        let isConfigured = queues[id].flatMap { consentRequest($0, settings) }?.isConfigured == true
        // A configured command is the person's already: whatever its length, it only has to come back as it was shown.
        let command = isConfigured ? params.verify : try Self.command(params.verify)
        // From here to the stored answer nothing suspends: what is answered is what is asked.
        let queue = try loaded(id)
        guard !queue.isRemoving, let request = consentRequest(queue, settings), request.id == params.requestID else {
            // A fetch may have brought another command: whoever answered sees what is asked now.
            await refreshConsent(id)
            publish(id)
            throw ProtocolError(code: .notFound, message: "The merge queue's request changed or was answered already")
        }
        let consent = queue.record.consent
        let isMine = { (entry: MergeQueueEntry) -> Bool in
            entry.state == .waiting && entry.awaitsConsent == true && Self.asked(entry, consent, settings)?.id == request.id
        }
        let mine = queue.entries.filter(isMine)
        guard params.allow else {
            try change(id) { [now = now()] record, entries in
                record.notifiedRequest = nil
                for index in entries.indices where isMine(entries[index]) {
                    entries[index].state = .returned
                    entries[index].awaitsConsent = nil
                    entries[index].failure = MergeQueueFailure(kind: .declined, message: "The person declined the request to land it")
                    entries[index].finishedAt = now
                    entries[index].undelivered = true
                }
            }
            for entry in mine { await releaseEntry(entry) }
            kick(id)
            return
        }
        guard let target = mine.first?.target, let current = settings[target] else { throw ProtocolError(code: .notFound, message: "Nothing waits for this answer any more") }
        if request.isConfigured, command.flatMap(MergeQueueText.asShown) != request.verify {
            throw ProtocolError(code: .invalidRequest, message: "The command is set by mergeQueue.verify in the project's settings: change it there")
        }
        // An app that doesn't know the field approved something it never showed.
        guard params.landed.flatMap(MergeQueueText.asShown) == request.landed else {
            throw ProtocolError(
                code: .invalidRequest,
                message: "\(target.branch) also runs a command after each landing, which this app didn't show: update Percolator on this device, or answer on another")
        }
        let old = consent.flatMap { $0.target == target ? $0 : nil }
        var answered = old?.answered ?? []
        for proposed in mine.compactMap(\.proposed) where !answered.contains(proposed) { answered.append(proposed) }
        let configured = current.verify?.text
        let new = MergeQueueStoredConsent(
            target: target, verify: configured ?? command, configured: configured,
            sharedVerify: current.verify?.isShared == true ? configured : old?.sharedVerify, sharedLanded: request.landed ?? old?.sharedLanded,
            answered: answered.suffix(MergeQueueStoredConsent.maxAnswered), at: now())
        let restarts = consent?.lastApproval != new.lastApproval
        try change(id) { record, entries in
            record.consent = new
            record.notifiedRequest = nil
            if record.pause?.reason == .settings { record.pause = nil }
            if restarts { Self.takeBack(&entries) }
            for index in entries.indices where entries[index].state == .waiting {
                // One target per project: what was submitted for an older one goes where the person says now.
                entries[index].target = target
                entries[index].hold(new, settings)
            }
        }
        if restarts { cancelCurrentRun(id) }
        kick(id)
        checkFolder(id)
    }

    /// Takes the approval back: a run stops (a started push doesn't), everything waiting is held for a new answer.
    func forgetConsent(_ id: ProjectID) throws {
        guard try loaded(id).record.consent != nil else { return }
        try change(id) { record, entries in
            record.consent = nil
            record.notifiedRequest = nil
            // Nothing is checked without an approval.
            record.checksTarget = false
            record.failedSession = nil
            Self.takeBack(&entries)
            for index in entries.indices where entries[index].state == .waiting { entries[index].hold(nil, [:]) }
        }
        cancelCurrentRun(id)
        kick(id)
        checkFolder(id)
    }

    /// Fills in what a consent from before ADR 0063 doesn't hold.
    func carryOver(_ id: ProjectID, _ trusted: MergeQueueCommands) {
        guard let consent = try? loaded(id).record.consent, consent.sharedVerify == nil, consent.sharedLanded == nil else { return }
        do {
            try change(id) { record, _ in
                record.consent?.sharedVerify = trusted.verify
                record.consent?.sharedLanded = trusted.landed
            }
        } catch {
            Self.logger.error("Couldn't carry over the approval of \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// The project's settings or trust may have changed.
    func configChanged(_ id: ProjectID) async {
        guard let queue = try? loaded(id), queue.isUsed else { return }
        await refreshConsent(id)
        publish(id)
        kick(id)
        checkFolder(id)
    }
}

extension MergeQueueEntry {
    mutating func hold(_ consent: MergeQueueStoredConsent?, _ settings: MergeQueue.SettingsByTarget) {
        awaitsConsent = consent.map { $0.covers(self, settings[$0.target]) } == true ? nil : true
    }
}

extension MergeQueueTarget {
    var shown: MergeQueueDestination { MergeQueueDestination(remote: remote, url: GitRemote.withoutCredentials(url), branch: branch) }
}

extension MergeQueueStoredConsent {
    /// What is approved, also while `settings` ask for something else.
    func shown(_ settings: LandingSettings?) -> MergeQueueConsent {
        let verify = settings?.verify.flatMap { allows(verify: $0) ? $0.text : nil }
        let landed = settings?.landed.flatMap { allows(landed: $0) ? $0.text : nil }
        return MergeQueueConsent(
            destination: target.shown, verify: verify ?? lastApproval.verify, isConfigured: verify != nil,
            landed: landed ?? (settings?.landed == nil ? nil : sharedLanded), approvedAt: at)
    }
}
