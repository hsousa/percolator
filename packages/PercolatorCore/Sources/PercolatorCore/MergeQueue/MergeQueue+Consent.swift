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

    /// What applies now; nil: nothing may run.
    func approval(_ id: ProjectID) async -> MergeQueueApproval? {
        if let override = host.approvalOverride { return await override(id) }
        let configured = await host.configured(id)
        return queues[id]?.record.consent?.approval(configured: configured)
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
        let configured = await host.configured(id)
        guard queues[id]?.isRemoving == false else { return }
        do {
            var restarts = false
            try change(id) { record, entries in
                // The run under way was started for what applied until now.
                if let consent = record.consent, consent.approval(configured: consent.configured) != consent.approval(configured: configured) {
                    restarts = true
                    Self.takeBack(&entries)
                    if consent.approval(configured: configured) == nil {
                        // Nothing is checked without an approval, the target neither.
                        record.checksTarget = false
                        record.failedSession = nil
                    }
                }
                if let configured { record.consent?.configured = configured }
                for index in entries.indices where entries[index].state == .waiting {
                    entries[index].hold(record.consent, configured: configured)
                }
            }
            if restarts { cancelCurrentRun(id) }
        } catch {
            Self.logger.error("Couldn't check the approval of \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        await notifyRequest(id, configured: configured)
    }

    /// Tells the person of a request once, also over restarts.
    private func notifyRequest(_ id: ProjectID, configured: String?) async {
        guard let queue = queues[id], let request = consentRequest(queue, configured: configured), queue.record.notifiedRequest != request.id else { return }
        do {
            try change(id) { record, _ in record.notifiedRequest = request.id }
        } catch {
            return
        }
        await host.consentRequested(id, request)
    }

    // MARK: The request

    /// What the person is asked now: about the oldest entry held back.
    func consentRequest(_ queue: ProjectQueue, configured: String?) -> MergeQueueConsentRequest? {
        let held = queue.entries.filter { $0.state == .waiting && $0.awaitsConsent == true }
        guard let entry = held.min(by: { $0.submittedAt < $1.submittedAt }), let target = entry.target else { return nil }
        let consent = queue.record.consent
        let verify = Self.shownCommand(entry, consent, configured: configured)
        return MergeQueueConsentRequest(
            id: Self.requestID(target, verify: verify, isConfigured: configured != nil), destination: target.shown, verify: verify,
            isConfigured: configured != nil, replaces: consent?.shown(configured: configured), sessionID: entry.sessionID,
            requestedAt: entry.submittedAt)
    }

    /// The trusted config's, the proposed one, else what applied until now.
    private static func shownCommand(_ entry: MergeQueueEntry, _ consent: MergeQueueStoredConsent?, configured: String?) -> String? {
        configured ?? entry.proposed ?? consent?.configured ?? consent?.verify
    }

    private static func requestID(_ target: MergeQueueTarget, verify: String?, isConfigured: Bool) -> String {
        // Lengths before the parts: no two requests run together into the same text.
        let parts = [target.remote, target.url, target.branch, verify == nil ? "none" : "some", verify ?? "", isConfigured ? "config" : "asked"]
        let text = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The person's answer to `requestID`. Allowed: `verify` (nil: no checks) applies to everything waiting from now on, and
    /// a run under another approval starts over. Denied: the entries it held back return to their sessions.
    func answerConsent(_ params: MergeQueueConsentAnswerParams) async throws {
        let id = params.projectID
        let configured = await host.configured(id)
        // A configured command is the person's already: whatever its length, it only has to come back as it was shown.
        let command = configured == nil ? try Self.command(params.verify) : params.verify
        // From here to the stored answer nothing suspends: what is answered is what is asked.
        let queue = try loaded(id)
        guard !queue.isRemoving, let request = consentRequest(queue, configured: configured), request.id == params.requestID else {
            throw ProtocolError(code: .notFound, message: "The merge queue's request changed or was answered already")
        }
        let consent = queue.record.consent
        let isMine = { (entry: MergeQueueEntry) -> Bool in
            guard entry.state == .waiting, entry.awaitsConsent == true, let target = entry.target else { return false }
            return request.id == Self.requestID(
                target, verify: Self.shownCommand(entry, consent, configured: configured), isConfigured: configured != nil)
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
        guard let target = mine.first?.target else { throw ProtocolError(code: .notFound, message: "Nothing waits for this answer any more") }
        if let configured, command.flatMap(MergeQueueText.asShown) != configured {
            throw ProtocolError(code: .invalidRequest, message: "The command is set by mergeQueue.verify in the project's settings: change it there")
        }
        let old = consent.flatMap { $0.target == target ? $0 : nil }
        var answered = old?.answered ?? []
        for proposed in mine.compactMap(\.proposed) where !answered.contains(proposed) { answered.append(proposed) }
        let new = MergeQueueStoredConsent(
            target: target, verify: configured ?? command, configured: configured, answered: answered.suffix(MergeQueueStoredConsent.maxAnswered), at: now())
        let restarts = consent?.approval(configured: configured) != new.approval(configured: configured)
        try change(id) { record, entries in
            record.consent = new
            record.notifiedRequest = nil
            if record.pause?.reason == .settings { record.pause = nil }
            if restarts { Self.takeBack(&entries) }
            for index in entries.indices where entries[index].state == .waiting {
                // One target per project: what was submitted for an older one goes where the person says now.
                entries[index].target = target
                entries[index].hold(new, configured: configured)
            }
        }
        if restarts { cancelCurrentRun(id) }
        kick(id)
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
            for index in entries.indices where entries[index].state == .waiting { entries[index].hold(nil, configured: nil) }
        }
        cancelCurrentRun(id)
        kick(id)
    }

    /// `mergeQueue.verify` may have changed.
    func configChanged(_ id: ProjectID) async {
        guard let queue = try? loaded(id), queue.isUsed else { return }
        await refreshConsent(id)
        publish(id)
        kick(id)
    }
}

extension MergeQueueEntry {
    mutating func hold(_ consent: MergeQueueStoredConsent?, configured: String?) {
        awaitsConsent = consent?.covers(self, configured: configured) == true ? nil : true
    }
}

extension MergeQueueTarget {
    var shown: MergeQueueDestination { MergeQueueDestination(remote: remote, url: GitRemote.withoutCredentials(url), branch: branch) }
}

extension MergeQueueStoredConsent {
    func shown(configured now: String?) -> MergeQueueConsent {
        MergeQueueConsent(destination: target.shown, verify: now ?? configured ?? verify, isConfigured: now != nil, approvedAt: at)
    }
}
