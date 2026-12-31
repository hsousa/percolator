import Foundation
import PercolatorProtocol
import os

private let sectionLogger = Logger(subsystem: "dev.percolator.daemon", category: "browser-section")

/// Percolator's section in issue pages (#1707, ADR 0073): the daemon says what it shows and where, the host draws it and
/// reports a person's click, the daemon tells the connection that clicked.
extension BrowserService {
    struct IssueSections {
        struct Sent: Equatable {
            /// The host that took it (`hostLaunch`).
            var launch: Int
            /// Nil: told to show none.
            var section: Content?
        }
        struct Content: Equatable {
            var url: String
            var state: String
        }

        /// What each tab's host tab was last told and took. Gone with the host tab.
        var sent: [BrowserTabID: Sent] = [:]
        /// Tabs with a send under way (at most one each), and whether something may have changed since it read the store.
        var sending: [BrowserTabID: Bool] = [:]
        /// The host that doesn't know the op (an older one still running).
        var unsupported: Int?
        /// The names of the persons' connections in `by`; never reused.
        var names: [UUID: String] = [:]
        var nextName = 0
    }

    /// Tells the host every section that changed. Cheap when none did: runs on each session change.
    func syncIssueSections() async {
        guard !stopped, let launch = hostLaunch, sections.unsupported != launch, !hostTabs.isEmpty else { return }
        let wanted = await store.issueSections(of: Set(hostTabs.keys))
        for id in Array(hostTabs.keys) {
            // A send under way may have read the store before this change.
            if sections.sending[id] != nil { sections.sending[id] = true } else if needsSection(id, wanted[id]) { sendSection(id) }
        }
    }

    private func needsSection(_ id: BrowserTabID, _ wanted: BrowserTabSection?) -> Bool {
        let content = wanted.map { IssueSections.Content(url: $0.url, state: $0.state.json) }
        // A host tab that was never told of one shows none.
        guard let sent = sections.sent[id], sent.launch == hostLaunch else { return content != nil }
        return sent.section != content
    }

    /// Sends the tab's newest section until nothing changed meanwhile. Only to the running host: never launches one for this.
    private func sendSection(_ id: BrowserTabID) {
        sections.sending[id] = false
        Task {
            repeat {
                self.sections.sending[id] = false
                await self.sendSectionOnce(id)
            } while self.sections.sending[id] == true && !self.stopped
            self.sections.sending[id] = nil
        }
    }

    private func sendSectionOnce(_ id: BrowserTabID) async {
        let wanted = await store.issueSections(of: [id])[id]
        guard !stopped, let client, let launch = hostLaunch, let session = hostTabs[id], needsSection(id, wanted) else { return }
        let content = wanted.map { IssueSections.Content(url: $0.url, state: $0.state.json) }
        do {
            let request = BrowserHostRequest.section(tab: id.local, content.map { ($0.url, $0.state) })
            guard try await client.sendToRunningHost(request, launch: launch) != nil else { return }
            // The host tab it reached is gone (closed, asleep, another host): the next one starts without.
            guard hostLaunch == launch, hostTabs[id] == session else { return }
            sections.sent[id] = IssueSections.Sent(launch: launch, section: content)
        } catch BrowserHostError.host("unknownOp", _) {
            sections.unsupported = launch
        } catch {
            // No page yet: its `ctx` tries again.
            sectionLogger.info("the issue section of a browser tab wasn't taken: \(String(describing: error), privacy: .public)")
        }
    }

    /// The name in `by` of a person's input on tab `id`; nil when its host tab never took a section (an older host refuses it).
    func inputName(of connection: UUID?, on id: BrowserTabID) -> String? {
        guard let connection, let sent = sections.sent[id], sent.launch == hostLaunch else { return nil }
        if let name = sections.names[connection] { return name }
        sections.nextName += 1
        let name = String(sections.nextName)
        sections.names[connection] = name
        return name
    }

    /// The host matched a click to a person's input: tells that person's connection, when the click still means what the tab
    /// shows now. Everything in the event but `by` comes from the page's side.
    func foldSectionClick(_ event: BrowserHostEvent, tab id: BrowserTabID) async {
        guard let by = event.data["by"], let connection = sections.names.first(where: { $0.value == by })?.key,
              hostTabs[id] != nil, let shown = await store.issueSections(of: [id])[id], event.data["issue"] == shown.state.issue else { return }
        switch event.data["action"] {
        case "show": guard let session = shown.state.session, session.own != true else { return }
        case "start": guard shown.state.session == nil else { return }
        default: return
        }
        let action = BrowserSectionAction(sessionID: shown.session, tabID: id, item: shown.item)
        await store.publishNotice(.browserSectionAction(action), only: connection)
    }

    /// Test seam: no section is being sent.
    var sectionsAreIdle: Bool { sections.sending.isEmpty }
}
