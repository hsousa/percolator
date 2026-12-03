// swiftlint:disable line_length - frozen wire JSON, one message per line
import Foundation
import Testing
@testable import PercolatorProtocol

/// Golden JSON frozen with a floor (ADR 0036): every request a peer at that floor may send, and its handshake, must keep
/// decoding while the floor is inside the window. A field made required, a method removed or a raw value renamed fails
/// here. Freeze a new set (`WireSurfaceTests.allRequests()` encoded, one envelope per line) whenever `minimumPeer`
/// moves; drop a set only once the floor passes it.
enum ProtocolFloorGoldens {
    /// Request envelopes by floor.
    static let requests: [Int: [String]] = [
        171: [
            #"{"id":1,"method":"hello","params":{"clientKind":"test","protocolVersion":0},"type":"req"}"#,
            #"{"id":2,"method":"project.add","params":{"path":"/"},"type":"req"}"#,
            #"{"id":3,"method":"host.browse","params":{"path":"/"},"type":"req"}"#,
            #"{"id":4,"method":"project.trust","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":5,"method":"project.setTrust","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":6,"method":"project.trustFile","params":{"file":".mcp.json","projectID":"h:p"},"type":"req"}"#,
            #"{"id":7,"method":"project.updateSetting","params":{"key":"appearance.tint","projectID":"h:p","user":{"remove":true}},"type":"req"}"#,
            #"{"id":8,"method":"project.branches","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":9,"method":"project.iconImage","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":10,"method":"project.importIcon","params":{"data":"","ext":"png","projectID":"h:p"},"type":"req"}"#,
            #"{"id":11,"method":"project.iconCandidates","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":12,"method":"project.emptyWorktreePool","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":13,"method":"disk.usage","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":14,"method":"disk.reclaim","params":{"dryRun":true,"projectID":"h:p"},"type":"req"}"#,
            #"{"id":15,"method":"link.preview","params":{"url":"https://example.com"},"type":"req"}"#,
            #"{"id":16,"method":"project.rename","params":{"name":"n","projectID":"h:p"},"type":"req"}"#,
            #"{"id":17,"method":"project.remove","params":{"force":false,"projectID":"h:p","removeWorktrees":false},"type":"req"}"#,
            #"{"id":18,"method":"sidebar.apply","params":{"ops":[{"moveProject":{"_0":"h:p","group":"h:g","index":0}},{"moveGroup":{"_0":"h:g","index":0}},{"createGroup":{"_0":"h:g","index":0,"name":"g","projectIDs":["h:p"]}},{"renameGroup":{"_0":"h:g","name":"g"}},{"deleteGroup":{"_0":"h:g"}},{"moveSession":{"_0":"h:p","_1":"h:s","index":0}},{"setProjectSort":{"_0":"alphabetical"}},{"setSessionSort":{"_0":"recentActivity"}}]},"type":"req"}"#,
            #"{"id":19,"method":"session.create","params":{"name":"n","projectID":"h:p"},"type":"req"}"#,
            #"{"id":20,"method":"session.fork","params":{"agentID":"h:a","messageID":"msg_1","name":"n","sessionID":"h:s","workspace":{"same":{}}},"type":"req"}"#,
            #"{"id":21,"method":"session.previewWorkspace","params":{"name":"n","projectID":"h:p"},"type":"req"}"#,
            #"{"id":22,"method":"session.archive","params":{"force":false,"removeWorktree":false,"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":23,"method":"session.unarchive","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":24,"method":"session.rename","params":{"branch":"b","name":"n","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":25,"method":"session.report","params":{"sessionID":"h:s","state":"done","summary":"s"},"type":"req"}"#,
            #"{"id":26,"method":"session.spawn","params":{"prompt":"p","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":27,"method":"session.plan","params":{"items":[{"purpose":"p","title":"t"}],"mode":"parallel","sessionID":"h:s","summary":"s"},"type":"req"}"#,
            #"{"id":28,"method":"session.plan.answer","params":{"answer":"deny","planID":"p","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":29,"method":"session.list","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":30,"method":"session.send","params":{"sessionID":"h:s","text":"t","to":"h:s"},"type":"req"}"#,
            #"{"id":31,"method":"session.heldMessage.answer","params":{"messageID":"m","release":true},"type":"req"}"#,
            #"{"id":32,"method":"session.revokePlan","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":33,"method":"session.detach","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":34,"method":"session.stop","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":35,"method":"layout.apply","params":{"ops":[{"closeTab":{"_0":{"kind":"diff"}}}],"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":36,"method":"layout.reveal","params":{"sessionID":"h:s","surface":{"kind":"diff"}},"type":"req"}"#,
            #"{"id":37,"method":"session.markSeen","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":38,"method":"session.visible","params":{"sessionIDs":["h:s"]},"type":"req"}"#,
            #"{"id":39,"method":"browser.open","params":{"sessionID":"h:s","url":""},"type":"req"}"#,
            #"{"id":40,"method":"browser.setAppearance","params":{"appearance":"dark","tabID":"h:b"},"type":"req"}"#,
            #"{"id":41,"method":"agent.prompt","params":{"agentID":"h:a","text":""},"type":"req"}"#,
            #"{"id":42,"method":"agent.interrupt","params":{"agentID":"h:a"},"type":"req"}"#,
            #"{"id":43,"method":"agent.respond","params":{"agentID":"h:a","decision":{"allow":{}},"requestID":"r"},"type":"req"}"#,
            #"{"id":44,"method":"agent.subscribe","params":{"agentID":"h:a"},"type":"req"}"#,
            #"{"id":45,"method":"agent.unsubscribe","params":{"agentID":"h:a"},"type":"req"}"#,
            #"{"id":46,"method":"agent.history","params":{"agentID":"h:a","before":0},"type":"req"}"#,
            #"{"id":47,"method":"history.search","params":{"query":"q"},"type":"req"}"#,
            #"{"id":48,"method":"history.read","params":{},"type":"req"}"#,
            #"{"id":49,"method":"agent.clear","params":{"agentID":"h:a"},"type":"req"}"#,
            #"{"id":50,"method":"agent.setProvider","params":{"agentID":"h:a","provider":"codex"},"type":"req"}"#,
            #"{"id":51,"method":"agent.compact","params":{"agentID":"h:a"},"type":"req"}"#,
            #"{"id":52,"method":"agent.queueSendNow","params":{"agentID":"h:a","id":"q"},"type":"req"}"#,
            #"{"id":53,"method":"agent.queueCancel","params":{"agentID":"h:a","id":"q"},"type":"req"}"#,
            #"{"id":54,"method":"agent.queueTake","params":{"agentID":"h:a","id":"q"},"type":"req"}"#,
            #"{"id":55,"method":"attachment.begin","params":{"agentID":"h:a","mimeType":"text/plain","name":"a","size":0},"type":"req"}"#,
            #"{"id":56,"method":"attachment.finish","params":{"uploadID":1},"type":"req"}"#,
            #"{"id":57,"method":"attachment.cancel","params":{"uploadID":1},"type":"req"}"#,
            #"{"id":58,"method":"attachment.read","params":{"agentID":"h:a","id":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},"type":"req"}"#,
            #"{"id":59,"method":"attachment.derive","params":{"agentID":"h:a","id":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855","imageSize":"medium"},"type":"req"}"#,
            #"{"id":60,"method":"attachment.movePending","params":{"agentID":"h:a","fromProjectID":"h:p","toProjectID":"h:p"},"type":"req"}"#,
            #"{"id":61,"method":"attachment.discardPending","params":{"agentID":"h:a","projectID":"h:p"},"type":"req"}"#,
            #"{"id":62,"method":"task.output","params":{"agentID":"h:a","taskID":"t"},"type":"req"}"#,
            #"{"id":63,"method":"task.stop","params":{"agentID":"h:a","taskID":"t"},"type":"req"}"#,
            #"{"id":64,"method":"terminal.open","params":{"cols":80,"rows":24,"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":65,"method":"terminal.close","params":{"terminalID":"h:t"},"type":"req"}"#,
            #"{"id":66,"method":"terminal.restart","params":{"cols":80,"rows":24,"terminalID":"h:t"},"type":"req"}"#,
            #"{"id":67,"method":"terminal.resize","params":{"cols":80,"rows":24,"terminalID":"h:t"},"type":"req"}"#,
            #"{"id":68,"method":"terminal.subscribe","params":{"streamID":1,"terminalID":"h:t"},"type":"req"}"#,
            #"{"id":69,"method":"terminal.unsubscribe","params":{"terminalID":"h:t"},"type":"req"}"#,
            #"{"id":70,"method":"diff.subscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":71,"method":"diff.unsubscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":72,"method":"diff.file","params":{"path":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":73,"method":"diff.blob","params":{"path":"a","sessionID":"h:s","side":"base"},"type":"req"}"#,
            #"{"id":74,"method":"diff.commit","params":{"sessionID":"h:s","sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"type":"req"}"#,
            #"{"id":75,"method":"files.list","params":{"path":"","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":76,"method":"files.read","params":{"path":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":77,"method":"files.search","params":{"query":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":78,"method":"files.subscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":79,"method":"files.unsubscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":80,"method":"files.readRange","params":{"length":1,"offset":0,"path":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":81,"method":"files.watch","params":{"path":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":82,"method":"files.unwatch","params":{"path":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":83,"method":"editor.open","params":{"path":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":84,"method":"editor.edit","params":{"baseRevision":0,"bufferID":"b","epoch":"e","ops":[],"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":85,"method":"editor.close","params":{"bufferID":"b","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":86,"method":"editor.saveCopy","params":{"bufferID":"b","path":"c","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":87,"method":"editor.select","params":{"bufferID":"b","epoch":"e","length":0,"location":0,"revision":1,"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":88,"method":"editor.selection","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":89,"method":"preview.open","params":{"path":"a","sessionID":"h:s"},"type":"req"}"#,
            #"{"id":90,"method":"ports.subscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":91,"method":"ports.unsubscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":92,"method":"account.list","type":"req"}"#,
            #"{"id":93,"method":"account.create","params":{"label":"l"},"type":"req"}"#,
            #"{"id":94,"method":"account.rename","params":{"accountID":"a","label":"l"},"type":"req"}"#,
            #"{"id":95,"method":"account.remove","params":{"accountID":"a","force":false},"type":"req"}"#,
            #"{"id":96,"method":"account.refresh","params":{"accountID":"a"},"type":"req"}"#,
            #"{"id":97,"method":"account.login","params":{"accountID":"a","isNewAccount":false},"type":"req"}"#,
            #"{"id":98,"method":"account.loginSubmitCode","params":{"accountID":"a","code":"c"},"type":"req"}"#,
            #"{"id":99,"method":"account.loginCancel","params":{"accountID":"a"},"type":"req"}"#,
            #"{"id":100,"method":"session.setAccount","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":101,"method":"project.setDefaultAccount","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":102,"method":"project.setDefault","params":{"projectID":"h:p"},"type":"req"}"#,
            #"{"id":103,"method":"project.setPlanApproval","params":{"projectID":"h:p","value":"allow"},"type":"req"}"#,
            #"{"id":104,"method":"project.setUITestsScreen","params":{"allowed":false,"projectID":"h:p"},"type":"req"}"#,
            #"{"id":105,"method":"account.setDefault","params":{},"type":"req"}"#,
            #"{"id":106,"method":"usage.refresh","params":{"accountID":"a"},"type":"req"}"#,
            #"{"id":107,"method":"slashCommands.used","params":{"name":"a","provider":"claude"},"type":"req"}"#,
            #"{"id":108,"method":"agent.setSettings","params":{"agentID":"h:a","settings":{}},"type":"req"}"#,
            #"{"id":109,"method":"pairing.approve","params":"p","type":"req"}"#,
            #"{"id":110,"method":"pairing.deny","params":"p","type":"req"}"#,
            #"{"id":111,"method":"device.list","type":"req"}"#,
            #"{"id":112,"method":"device.revoke","params":"d-00000000","type":"req"}"#,
            #"{"id":113,"method":"push.register","params":{"id":"r","key":"k","kinds":["waiting"],"muted":true,"relay":"https://push.butitworks.com"},"type":"req"}"#,
            #"{"id":114,"method":"push.unregister","type":"req"}"#,
            #"{"id":115,"method":"push.test","params":{"deviceID":"d-00000000"},"type":"req"}"#,
            #"{"id":116,"method":"remote.status","type":"req"}"#,
            #"{"id":117,"method":"remote.configure","params":{"enabled":true},"type":"req"}"#,
            #"{"id":118,"method":"remote.interfaces","type":"req"}"#,
            #"{"id":119,"method":"invitation.create","type":"req"}"#,
            #"{"id":120,"method":"invitation.cancel","params":"i","type":"req"}"#,
            #"{"id":121,"method":"daemon.shutdown","params":{"restart":true},"type":"req"}"#,
            #"{"id":122,"method":"daemon.cancelDrain","type":"req"}"#,
            #"{"id":123,"method":"host.checkAccess","type":"req"}"#,
            #"{"id":124,"method":"vmImage.status","type":"req"}"#,
            #"{"id":125,"method":"vmImage.setup","params":{"source":"r:27","update":true,"xcode":"27.2"},"type":"req"}"#,
            #"{"id":126,"method":"vmImage.cancel","type":"req"}"#,
            #"{"id":127,"method":"vmImage.delete","params":{"build":"27A1"},"type":"req"}"#,
            #"{"id":128,"method":"project.setXcode","params":{"projectID":"h:p","xcode":"27.2"},"type":"req"}"#,
            #"{"id":129,"method":"session.setXcode","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":130,"method":"xcode.list","type":"req"}"#,
            #"{"id":131,"method":"providers.check","type":"req"}"#,
            #"{"id":132,"method":"host.setSetting","params":{"key":"xcslot.shims","value":{"bool":false}},"type":"req"}"#,
            #"{"id":133,"method":"host.setUserShims","params":{"installed":true},"type":"req"}"#,
            #"{"id":134,"method":"notifications.subscribe","params":{"kinds":["waiting"],"viewing":["h:s"]},"type":"req"}"#,
            #"{"id":135,"method":"client.activity","params":{"idleSeconds":30,"notificationsAllowed":true,"state":"idle"},"type":"req"}"#,
            #"{"id":136,"method":"slots.subscribe","type":"req"}"#,
            #"{"id":137,"method":"slots.unsubscribe","type":"req"}"#,
            #"{"id":138,"method":"slots.prioritize","params":{"minutes":30,"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":139,"method":"slots.cancel","params":{"jobID":"build:1"},"type":"req"}"#,
            #"{"id":140,"method":"slots.follow","params":{"jobID":"build:1"},"type":"req"}"#,
            #"{"id":141,"method":"slots.unfollow","params":{"jobID":"build:1"},"type":"req"}"#,
            #"{"id":142,"method":"slots.timelines","type":"req"}"#,
            #"{"id":143,"method":"sub","params":"session:h:s","type":"req"}"#,
            #"{"id":144,"method":"unsub","params":"session:h:s","type":"req"}"#,
            #"{"id":145,"method":"simulator.list","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":146,"method":"simulator.boot","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":147,"method":"simulator.shutdown","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":148,"method":"simulator.attach","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":149,"method":"simulator.detach","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":150,"method":"simulator.control","params":{"sessionID":"h:s","setting":"appearance","udid":"U","value":"dark"},"type":"req"}"#,
            #"{"id":151,"method":"simulator.input","params":{"events":[],"seq":1,"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":152,"method":"simulator.screenshot","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":153,"method":"simulator.subscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":154,"method":"simulator.unsubscribe","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":155,"method":"simulator.recover","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":156,"method":"simulator.button","params":{"button":"home","sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":157,"method":"simulator.rotate","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":158,"method":"simulator.erase","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":159,"method":"simulator.openTab","params":{"sessionID":"h:s"},"type":"req"}"#,
            #"{"id":160,"method":"simulator.setTabDevice","params":{"sessionID":"h:s","tabID":"h:sim","udid":"U"},"type":"req"}"#,
            #"{"id":161,"method":"simulator.uiTree","params":{"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":162,"method":"simulator.app","params":{"action":"launch","sessionID":"h:s","udid":"U","value":"b"},"type":"req"}"#,
            #"{"id":163,"method":"simulator.text","params":{"keys":["return"],"sessionID":"h:s","text":"t","udid":"U"},"type":"req"}"#,
            #"{"id":164,"method":"browser.navigate","params":{"tabID":"h:b","url":"https://example.com/"},"type":"req"}"#,
            #"{"id":165,"method":"browser.back","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":166,"method":"browser.forward","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":167,"method":"browser.reload","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":168,"method":"browser.geometry","params":{"h":600,"scale":2,"tabID":"h:b","w":800},"type":"req"}"#,
            #"{"id":169,"method":"browser.input","params":{"args":{"phase":"down","type":"mouse","x":"1","y":"2"},"tabID":"h:b"},"type":"req"}"#,
            #"{"id":170,"method":"browser.zoom","params":{"level":1,"tabID":"h:b"},"type":"req"}"#,
            #"{"id":171,"method":"browser.control","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":172,"method":"simulator.fold","params":{"angle":90,"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":173,"method":"simulator.frameImage","params":{"frameID":"f","sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":174,"method":"simulator.ensure","params":{"sessionID":"h:s","type":"iPhone 17"},"type":"req"}"#,
            #"{"id":175,"method":"simulator.screenshot.read","params":{"id":"a","length":1,"offset":0,"sessionID":"h:s","udid":"U"},"type":"req"}"#,
            #"{"id":176,"method":"browser.viewer.attach","params":{"attached":true,"tabID":"h:b"},"type":"req"}"#,
            #"{"id":177,"method":"browser.native.answer","params":{"answer":{"index":0},"id":1,"tabID":"h:b"},"type":"req"}"#,
            #"{"id":178,"method":"browser.media.attach","params":{"codecs":[2],"maxFps":30,"maxPixels":4096,"tabID":"h:b"},"type":"req"}"#,
            #"{"id":179,"method":"browser.media.detach","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":180,"method":"browser.cdp","params":{"method":"Runtime.evaluate","params":{"expression":"1"},"tabID":"h:b"},"type":"req"}"#,
            #"{"id":181,"method":"browserSites.list","params":{"project":"/p"},"type":"req"}"#,
            #"{"id":182,"method":"browserSites.revoke","params":{"project":"/p","site":"example.com"},"type":"req"}"#,
            #"{"id":183,"method":"browserSites.answer","params":{"answer":"allowOnce","requestID":"r"},"type":"req"}"#,
            #"{"id":184,"method":"browserSites.clear","params":{"project":"/p","site":"example.com"},"type":"req"}"#,
            #"{"id":185,"method":"browser.inspector.open","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":186,"method":"browser.inspector.close","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":187,"method":"person.approval.answer","params":{"allow":true,"id":"r"},"type":"req"}"#,
        ],
    ]

    /// `Hello` and `Welcome` (minimal) by floor.
    static let hellos: [Int: String] = [171: #"{"clientKind":"ios","minimumPeer":171,"protocolVersion":171}"#]
    static let welcomes: [Int: String] = [171: #"{"daemonVersion":"1","hostID":"h","protocolVersion":171,"seq":0,"snapshot":{"accounts":[],"projects":[],"sessions":[]}}"#]
}

@Suite(.timeLimit(.minutes(1))) struct ProtocolFloorGoldenTests {
    /// The floors still inside the window (every frozen set at or above `minimumPeer`).
    private static var liveFloors: [Int] {
        ProtocolFloorGoldens.requests.keys.filter { $0 >= ProtocolVersion.minimumPeer && $0 <= ProtocolVersion.current }.sorted()
    }

    @Test func everyFrozenRequestStillDecodes() throws {
        for floor in Self.liveFloors {
            for json in ProtocolFloorGoldens.requests[floor] ?? [] {
                let envelope = try? PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8))
                #expect(envelope != nil, "floor \(floor): \(json)")
            }
        }
    }

    @Test func everyFrozenHandshakeStillDecodes() throws {
        for floor in Self.liveFloors {
            let hello = try PercolatorJSON.decoder().decode(Hello.self, from: Data(try #require(ProtocolFloorGoldens.hellos[floor]).utf8))
            #expect(hello.protocolVersion == floor)
            let welcome = try PercolatorJSON.decoder().decode(Welcome.self, from: Data(try #require(ProtocolFloorGoldens.welcomes[floor]).utf8))
            #expect(welcome.protocolVersion == floor)
        }
    }

    /// The floor is frozen (#1166): it always has its set, also before `current` rises past it.
    @Test func aFrozenFloorHasItsGoldens() {
        #expect(ProtocolFloorGoldens.requests[ProtocolVersion.minimumPeer] != nil)
        #expect(ProtocolFloorGoldens.hellos[ProtocolVersion.minimumPeer] != nil)
        #expect(ProtocolFloorGoldens.welcomes[ProtocolVersion.minimumPeer] != nil)
    }

    /// The frozen set covers every request method pinned at its floor.
    @Test func aFrozenSetCoversItsFloorsMethods() throws {
        for floor in Self.liveFloors {
            let methods = Set(try (ProtocolFloorGoldens.requests[floor] ?? []).map { json -> String in
                let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
                return try #require(object["method"] as? String)
            })
            #expect(methods == Set(WireSurfaceTests.requestSurfaces[floor] ?? []), "floor \(floor)")
        }
    }
}
