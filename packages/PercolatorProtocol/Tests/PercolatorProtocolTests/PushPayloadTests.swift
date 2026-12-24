import Foundation
import Testing
@testable import PercolatorProtocol

/// The sealed payload and hints a host pushes through the relay (#1126, ADR 0033).
@Suite(.timeLimit(.minutes(1))) struct PushPayloadTests {
    static let key = Data(repeating: 7, count: 32)
    static let otherKey = Data(repeating: 9, count: 32)
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static func alert(title: String = "Mac · demo · main", body: String = "Finished.", subtitle: String? = nil) -> PushAlert {
        PushAlert(
            hostID: "h", hostName: "Mac", sessionID: session, notificationID: "n1", kind: .finished, title: title, body: body,
            subtitle: subtitle, needsYouCount: 2, sentAt: Date(timeIntervalSince1970: 1_000))
    }

    @Test func aSealedPayloadOpensWithItsKeyAndDeviceID() throws {
        let json = try #require(Self.alert().fittedJSON())
        let sealed = try PushSeal.seal(json, key: Self.key, deviceID: "dev-1")
        #expect(sealed.first == PushSeal.version)
        let opened = try PushSeal.open(sealed, key: Self.key, deviceID: "dev-1")
        #expect(try PercolatorJSON.decoder().decode(PushAlert.self, from: opened) == Self.alert())
    }

    /// #1454: optional both ways, so an older host's alert opens and an older phone ignores it.
    @Test func anAlertNamesItsAgentAndOneWithoutStillReads() throws {
        var alert = Self.alert()
        let plain = try PercolatorJSON.encoder().encode(alert)
        #expect(!String(decoding: plain, as: UTF8.self).contains("agentID"))
        #expect(try PercolatorJSON.decoder().decode(PushAlert.self, from: plain).agentID == nil)
        alert.agentID = AgentID(host: HostID(rawValue: "h"), local: "a")
        #expect(try PercolatorJSON.decoder().decode(PushAlert.self, from: PercolatorJSON.encoder().encode(alert)) == alert)
    }

    @Test func anotherKeyOrDeviceIDOrAFlippedByteNeverOpens() throws {
        let sealed = try PushSeal.seal(Data("{}".utf8), key: Self.key, deviceID: "dev-1")
        #expect(throws: (any Error).self) { try PushSeal.open(sealed, key: Self.otherKey, deviceID: "dev-1") }
        #expect(throws: (any Error).self) { try PushSeal.open(sealed, key: Self.key, deviceID: "dev-2") }
        var flipped = sealed
        flipped[flipped.count - 1] ^= 1
        #expect(throws: (any Error).self) { try PushSeal.open(flipped, key: Self.key, deviceID: "dev-1") }
        var otherVersion = sealed
        otherVersion[0] = 2
        #expect(throws: PushSeal.Failure.unknownVersion(2)) { try PushSeal.open(otherVersion, key: Self.key, deviceID: "dev-1") }
        #expect(throws: PushSeal.Failure.tooShort) { try PushSeal.open(Data([1, 2]), key: Self.key, deviceID: "dev-1") }
        #expect(throws: PushSeal.Failure.badKey) { try PushSeal.seal(Data(), key: Data(count: 16), deviceID: "dev-1") }
    }

    @Test func eachSealUsesAFreshNonce() throws {
        let one = try PushSeal.seal(Data("{}".utf8), key: Self.key, deviceID: "d")
        let two = try PushSeal.seal(Data("{}".utf8), key: Self.key, deviceID: "d")
        #expect(one != two)
    }

    @Test func tagsAreStablePerKeyAndValueAndDifferAcrossKeysAndLabels() {
        let thread = PushSeal.tag("thread", "s1", key: Self.key)
        #expect(thread == PushSeal.tag("thread", "s1", key: Self.key))
        #expect(thread != PushSeal.tag("thread", "s2", key: Self.key))
        #expect(thread != PushSeal.tag("thread", "s1", key: Self.otherKey))
        #expect(thread != PushSeal.tag("collapse", "s1", key: Self.key))
        // The relay's tag rule: [A-Za-z0-9_-]{1,64}.
        #expect(thread.count == 32)
        #expect(thread.allSatisfy { $0.isHexDigit })
    }

    @Test func anOversizedAlertShortensItsBodyFirstThenTheTitle() throws {
        let long = String(repeating: "é", count: 3_000)
        let fitted = try #require(Self.alert(body: long).fittedJSON())
        #expect(fitted.count <= PushSeal.maxPlaintextBytes)
        let decoded = try PercolatorJSON.decoder().decode(PushAlert.self, from: fitted)
        #expect(decoded.title == Self.alert().title)
        #expect(decoded.body.hasSuffix("…"))
        #expect(decoded.body.count > 100)

        let both = try #require(Self.alert(title: long, body: long, subtitle: long).fittedJSON())
        let shrunk = try PercolatorJSON.decoder().decode(PushAlert.self, from: both)
        #expect(both.count <= PushSeal.maxPlaintextBytes)
        #expect(shrunk.body.isEmpty && shrunk.subtitle == nil)
        #expect(shrunk.title.hasSuffix("…"))
        // Sealed and base64'd, it stays within the relay's payload limit.
        let sealed = try PushSeal.seal(both, key: Self.key, deviceID: "d")
        #expect(sealed.base64EncodedString().count <= PushSeal.maxBase64Length)
    }

    @Test func anAlertThatCanNeverFitIsNil() {
        #expect(Self.alert().fittedJSON(maxBytes: 20) == nil)
    }

    @Test func anEmptySubtitleIsOmitted() throws {
        let json = try #require(Self.alert(subtitle: "").fittedJSON())
        #expect(!String(decoding: json, as: UTF8.self).contains("subtitle"))
    }

    @Test func aClearRoundTrips() throws {
        let clear = PushClear(hostID: "h", notificationIDs: ["a", "b"], needsYouCount: 0, sentAt: Date(timeIntervalSince1970: 1_000))
        let data = try PercolatorJSON.encoder().encode(clear)
        #expect(try PercolatorJSON.decoder().decode(PushClear.self, from: data) == clear)
        #expect(clear.v == 1)
    }

    /// #1129: `sentAt` orders a clear's count against alerts; a clear from a host before it reads as unordered.
    @Test func aClearWithoutSentAtStillDecodes() throws {
        let json = Data(#"{"v":1,"hostID":"h","notificationIDs":["a"],"needsYouCount":2}"#.utf8)
        let clear = try PercolatorJSON.decoder().decode(PushClear.self, from: json)
        #expect(clear.sentAt == nil)
        #expect(clear.needsYouCount == 2)
        let malformed = Data(#"{"v":1,"hostID":"h","notificationIDs":[],"needsYouCount":0,"sentAt":"soon"}"#.utf8)
        #expect(try PercolatorJSON.decoder().decode(PushClear.self, from: malformed).sentAt == nil)
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(clear), as: UTF8.self).contains("sentAt"))
    }

    /// #1131: a test alert belongs to no session; its JSON has no `sessionID` and still opens on the phone.
    @Test func aTestAlertHasNoSession() throws {
        let alert = PushAlert(
            hostID: "h", hostName: "Mac", sessionID: nil, notificationID: "t1", kind: .test, title: "Test notification from Mac",
            body: "b", needsYouCount: 0, sentAt: Date(timeIntervalSince1970: 1_000))
        let data = try #require(alert.fittedJSON())
        #expect(!String(decoding: data, as: UTF8.self).contains("sessionID"))
        #expect(try PercolatorJSON.decoder().decode(PushAlert.self, from: data) == alert)
        #expect(try PercolatorJSON.decoder().decode(PushAlert.self, from: PercolatorJSON.encoder().encode(Self.alert())).sessionID == Self.session)
    }
}

/// THE notification words both the Mac and the host's pushes show (#1126).
@Suite(.timeLimit(.minutes(1))) struct NotificationTextTests {
    static let host = HostID(rawValue: "h")

    static func session(pending: PendingRequestSummary? = nil, exit: String? = nil) -> Session {
        var agent = Agent(id: AgentID(host: host, local: "a"), conversationID: nil, previousConversationIDs: [])
        agent.pendingRequest = pending
        if let exit { agent.lastExit = AgentExit(reason: .crashed, message: exit, at: .distantPast) }
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
            status: .waiting, agents: [agent], createdAt: .distantPast, lastActivityAt: .distantPast)
    }

    @Test func aWaitingApprovalNamesItsToolAndDetailWhileTheAgentHoldsIt() {
        let request = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "touch x")
        let notification = HostNotification(
            id: "n", sessionID: Self.session().id, kind: .waiting,
            approval: HostNotificationApproval(agent: AgentID(host: Self.host, local: "a"), request: "r1"))
        let facts = NotificationText.Facts(notification, session: Self.session(pending: request), projectName: "demo", hostName: "Mac")
        let text = NotificationText.make(facts)
        #expect(text.title == "Mac · demo · main")
        #expect(text.body == "Approval needed: Bash · touch x")
        // Answered meanwhile: no tool or detail.
        let gone = NotificationText.Facts(notification, session: Self.session(), projectName: "demo", hostName: nil)
        #expect(NotificationText.make(gone).body == "Approval needed: a tool")
    }

    /// #438: a wait on a question says the agent's own question; a plain wait still says "Waiting for you."
    @Test func aQuestionSaysItsOwnWording() {
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion", detail: " Which store? ")
        let notification = HostNotification(id: "n", sessionID: Self.session().id, kind: .waiting)
        let facts = NotificationText.Facts(notification, session: Self.session(pending: question), projectName: "", hostName: nil)
        #expect(NotificationText.make(facts).body == "Which store?")
        let plain = NotificationText.Facts(notification, session: Self.session(), projectName: "", hostName: nil)
        #expect(NotificationText.make(plain).body == "Waiting for you.")
    }

    @Test func stoppedSaysTheExitMessage() {
        let notification = HostNotification(id: "n", sessionID: Self.session().id, kind: .stopped)
        let facts = NotificationText.Facts(notification, session: Self.session(exit: "crashed"), projectName: "", hostName: nil)
        #expect(NotificationText.make(facts) == NotificationText(title: "main", body: "crashed"))
    }

    /// ADR 0056: with several agents the words name the one it is about, and take its exit message.
    @Test func amongSeveralAgentsItNamesTheOneItIsAbout() {
        var session = Self.session(exit: "first crashed")
        let second = AgentID(host: Self.host, local: "b")
        let exit = AgentExit(reason: .crashed, message: "second crashed", at: .distantPast)
        session.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: [], lastExit: exit, title: "Review it"))
        func text(_ agent: AgentID?) -> NotificationText {
            NotificationText.make(NotificationText.Facts(
                HostNotification(id: "n", sessionID: session.id, kind: .stopped, agentID: agent), session: session, projectName: "demo", hostName: "Mac"))
        }
        #expect(text(second) == NotificationText(title: "Mac · demo · main · Review it", body: "second crashed"))
        #expect(text(nil) == NotificationText(title: "Mac · demo · main", body: "first crashed"), "an older daemon names none")
        session.agents.removeFirst()
        #expect(text(second).title == "Mac · demo · main", "alone, the session's name says it")
    }

    @Test func eachKindHasItsWords() {
        func body(_ kind: NotificationKind, body: String? = nil) -> String {
            NotificationText.make(NotificationText.Facts(kind: kind, sessionName: "s", projectName: "p", body: body)).body
        }
        #expect(body(.waiting) == "Waiting for you.")
        #expect(body(.finished) == "Finished.")
        #expect(body(.stopped) == "Stopped.")
        #expect(body(.limitReached) == "Usage limit reached.")
        #expect(body(.limitReset) == "Limit reset. You can continue.")
        #expect(body(.reportedDone, body: " ok ") == "Done: ok")
        #expect(body(.reportedBlocked) == "Blocked.")
        #expect(body(.reportedFailed, body: "x") == "Failed: x")
    }

    @Test func aLimitSaysWhenItResetsWithTheWeekdayOnlyWhenNotToday() {
        let utc = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US_POSIX")
        let now = Date(timeIntervalSince1970: 0)
        let today = NotificationText.limitBody(
            kind: .session, resetsAt: Date(timeIntervalSince1970: 3_600 * 15), now: now, locale: locale, timeZone: utc)
        #expect(today.hasPrefix("Session limit reached. Resets at "))
        #expect(today.contains("3:00"))
        let later = NotificationText.limitBody(
            kind: .weekly, resetsAt: Date(timeIntervalSince1970: 86_400 * 2), now: now, locale: locale, timeZone: utc)
        #expect(later.hasPrefix("Weekly limit reached. Resets at Sat"))
        #expect(NotificationText.make(
            NotificationText.Facts(kind: .limitReached, sessionName: "s", projectName: "", resetsAt: Date(timeIntervalSince1970: 60)),
            now: now, locale: locale, timeZone: utc).body.contains("Resets at"))
    }

    @Test func terminalAndSiteWordsCarryTheHost() {
        let terminal = NotificationText.make(
            NotificationText.Facts(kind: .terminal, sessionName: "main", projectName: "p", hostName: "Mac", title: "Build", body: "ok"))
        #expect(terminal == NotificationText(title: "Mac · Build", body: "ok", subtitle: "Mac · main · Terminal"))
        let site = NotificationText.make(
            NotificationText.Facts(kind: .browserApproval, sessionName: "main", projectName: "p", hostName: "Mac", title: "x.com"))
        #expect(site == NotificationText(title: "Mac · Allow x.com?", body: "Mac · main · p"))
    }

    /// #1131: what `push.test` shows, named after the host.
    @Test func aTestNotificationNamesTheHost() {
        let text = NotificationText.test(hostName: "Studio")
        #expect(text.title == "Test notification from Studio")
        #expect(text.body == "Notifications from this Mac reach this device.")
        #expect(text.subtitle.isEmpty)
    }
}
