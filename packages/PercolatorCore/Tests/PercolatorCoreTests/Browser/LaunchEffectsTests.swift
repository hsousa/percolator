import Foundation
import Synchronization
import Testing

// Always-on tests of the pure launch-effect probes (`Support/LaunchEffects.swift`) that `RealBrowserHostLaunchTests`
// (#339, opt-in) relies on.
@Suite(.timeLimit(.minutes(1))) struct LaunchEffectsTests {
    @Test(arguments: [
        ("127.0.0.1", DestinationClass.loopback), ("127.255.0.9", .loopback), ("::1", .loopback),
        ("169.254.169.254", .linkLocal), ("fe80::1", .linkLocal), ("febf::1", .linkLocal),
        ("224.0.0.251", .multicast), ("239.255.255.250", .multicast), ("ff02::fb", .multicast),
        ("10.0.0.5", .privateLAN), ("172.16.0.1", .privateLAN), ("172.31.255.255", .privateLAN), ("172.32.0.1", .other),
        ("192.168.1.1", .privateLAN), ("100.64.0.1", .privateLAN), ("100.128.0.1", .other), ("fd00::1", .privateLAN),
        ("fc00::1", .privateLAN), ("8.8.8.8", .other), ("2001:4860:4860::8888", .other), ("0.0.0.0", .other),
        ("::ffff:192.168.1.1", .privateLAN), ("::ffff:127.0.0.1", .loopback), ("::ffff:8.8.8.8", .other),
    ])
    func classifiesLiterals(address: String, expected: DestinationClass) {
        #expect(DestinationClass.classify(address) == expected, "\(address)")
    }

    @Test(arguments: ["example.com", "localhost", "", "1.2.3", "[::1]", "127.0.0.1:80"])
    func nonLiteralsAreUnclassified(address: String) {
        #expect(DestinationClass.classify(address) == nil, "\(address)")
    }

    // MARK: NetLogScan

    static let constants = #"""
        {"logEventTypes":{"SOCKET_CONNECT":1,"URL_REQUEST_START_JOB":2,"HOST_RESOLVER_MANAGER_REQUEST":3,"SOCKET_ALIVE":45,"UDP_CONNECT":96,"UDP_LOCAL_ADDRESS":97,"UDP_BYTES_SENT":99,"UDP_SEND_ERROR":101},\#
        "logSourceType":{"SOCKET":10,"URL_REQUEST":2,"UDP_SOCKET":24,"UDP_CLIENT_SOCKET":49}}
        """#

    static func netLog(_ events: [String], closed: Bool = true) -> Data {
        let body = #"{"constants":\#(constants),"events":["# + events.joined(separator: ",\n")
        return Data((closed ? body + "]}" : body + ",\n").utf8)
    }

    static func event(_ type: Int, _ params: String, source: Int = 1, sourceType: Int = 10) -> String {
        #"{"params":\#(params),"phase":0,"source":{"id":\#(source),"type":\#(sourceType)},"time":"1","type":\#(type)}"#
    }

    @Test func loopbackOnlyNetLogHasNoViolations() throws {
        let log = Self.netLog([
            Self.event(1, #"{"address":"127.0.0.1:52011"}"#),
            Self.event(2, #"{"url":"http://127.0.0.1:52011/index.html","host":"127.0.0.1"}"#),
            Self.event(3, #"{"remote_address":"[::1]:80","local_address":"[::1]:61000","source_address":"127.0.0.1"}"#),
            Self.event(4, #"{"host":"localhost","nested":{"list":[{"url":"http://[::1]:9/"}]}}"#),
            Self.event(5, #"{"url":"about:blank","other":"192.168.1.20"}"#),
        ])
        #expect(try NetLogScan.violations(inNetLog: log) == [])
    }

    @Test func lanAddressIsAViolationNamingTheValue() throws {
        let log = Self.netLog([Self.event(1, #"{"address":"192.168.1.20:5353"}"#)])
        let found = try NetLogScan.violations(inNetLog: log)
        #expect(found == ["privateLAN 192.168.1.20:5353 (event type 1 SOCKET_CONNECT)"])
    }

    @Test func bracketedMulticastIsAViolation() throws {
        let log = Self.netLog([Self.event(7, #"{"nested":{"remote_address":"[ff02::fb]:5353"}}"#)])
        #expect(try NetLogScan.violations(inNetLog: log) == ["multicast [ff02::fb]:5353 (event type 7)"])
    }

    @Test func publicAddressInAURLIsAViolation() throws {
        let log = Self.netLog([Self.event(2, #"{"url":"https://8.8.8.8/dns-query"}"#)])
        #expect(try NetLogScan.violations(inNetLog: log) == ["other https://8.8.8.8/dns-query (event type 2 URL_REQUEST_START_JOB)"])
    }

    @Test func hostnameIsAViolation() throws {
        let log = Self.netLog([
            Self.event(3, #"{"host":"clients2.google.com"}"#),
            Self.event(3, #"{"url":"https://www.google.com/async/folae"}"#),
        ])
        #expect(try NetLogScan.violations(inNetLog: log) == ["hostname clients2.google.com", "hostname https://www.google.com/async/folae"])
    }

    @Test func udpConnectWithoutADatagramIsARouteLookup() throws {
        // Real sample (CEF 156, trimmed): HostResolver's IPv6 reachability probe at the first resolve.
        let log = Self.netLog([
            Self.event(45, #"{"source_dependency":{"id":17,"type":49}}"#, source: 18, sourceType: 24),
            Self.event(45, #"{"source_dependency":{"id":3,"type":31}}"#, source: 17, sourceType: 49),
            Self.event(96, #"{"address":"[2001:4860:4860::8888]:443"}"#, source: 18, sourceType: 24),
            Self.event(96, #"{"net_error":-109}"#, source: 18, sourceType: 24),
            Self.event(1, #"{"address":"[2001:4860:4860::8888]:443","net_error":-109}"#, source: 17, sourceType: 49),
        ])
        let scan = try NetLogScan.scan(inNetLog: log)
        #expect(scan.violations == [])
        #expect(scan.routeLookups == ["other [2001:4860:4860::8888]:443 (event type 96 UDP_CONNECT)",
                                      "other [2001:4860:4860::8888]:443 (event type 1 SOCKET_CONNECT)"])
    }

    @Test func udpSocketThatSendsIsAViolation() throws {
        // mDNS: the datagram goes out on the UDP_SOCKET source; the connect was logged on the client socket linked to it.
        let log = Self.netLog([
            Self.event(45, #"{"source_dependency":{"id":5,"type":49}}"#, source: 6, sourceType: 24),
            Self.event(1, #"{"address":"224.0.0.251:5353"}"#, source: 5, sourceType: 49),
            Self.event(99, #"{"byte_count":40}"#, source: 6, sourceType: 24),
        ])
        let scan = try NetLogScan.scan(inNetLog: log)
        #expect(scan.violations == ["multicast 224.0.0.251:5353 (event type 1 SOCKET_CONNECT)"])
        #expect(scan.routeLookups == [])
    }

    /// A silent UDP source (connect only, no datagram) named 18, linked to client socket 17.
    static func silentUDP(_ events: [String]) -> Data {
        netLog([Self.event(45, #"{"source_dependency":{"id":17,"type":49}}"#, source: 18, sourceType: 24)] + events)
    }

    @Test(arguments: [("192.168.1.5:443", "privateLAN"), ("[fd00::5]:443", "privateLAN"), ("224.0.0.251:5353", "multicast"),
                      ("[ff02::fb]:5353", "multicast"), ("169.254.1.1:80", "linkLocal")])
    func silentUDPConnectToALocalDestinationStillFails(address: String, kind: String) throws {
        let scan = try NetLogScan.scan(inNetLog: Self.silentUDP([
            Self.event(96, #"{"address":"\#(address)"}"#, source: 18, sourceType: 24),
        ]))
        #expect(scan.violations == ["\(kind) \(address) (event type 96 UDP_CONNECT)"])
        #expect(scan.routeLookups == [])
    }

    @Test func silentUDPConnectToAHostnameStillFails() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.silentUDP([
            Self.event(96, #"{"address":"dns.google:443"}"#, source: 18, sourceType: 24),
        ]))
        #expect(scan.violations == ["hostname dns.google:443"])
    }

    @Test func udpSendErrorIsNotSilent() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.silentUDP([
            Self.event(96, #"{"address":"8.8.4.4:53"}"#, source: 18, sourceType: 24),
            Self.event(101, #"{"net_error":-65}"#, source: 17, sourceType: 49),
        ]))
        #expect(scan.violations == ["other 8.8.4.4:53 (event type 96 UDP_CONNECT)"])
        #expect(scan.routeLookups == [])
    }

    @Test func onlyConnectEventsOnUDPSourceTypesAreExempt() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.netLog([
            // Not a connect event, on a silent UDP socket.
            Self.event(45, #"{"remote_address":"8.8.8.8:53"}"#, source: 18, sourceType: 24),
            // A connect event on a silent source that isn't a UDP source type.
            Self.event(1, #"{"address":"8.8.8.8:443"}"#, source: 2, sourceType: 10),
        ]))
        #expect(scan.violations == ["other 8.8.8.8:53 (event type 45 SOCKET_ALIVE)", "other 8.8.8.8:443 (event type 1 SOCKET_CONNECT)"])
        #expect(scan.routeLookups == [])
    }

    @Test func routeLookupsDropWhatIsAlsoAViolation() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.silentUDP([
            Self.event(96, #"{"address":"8.8.8.8:443"}"#, source: 18, sourceType: 24),
            Self.event(96, #"{"address":"8.8.8.8:443"}"#, source: 30, sourceType: 24),
            Self.event(99, #"{"byte_count":30}"#, source: 30, sourceType: 24),
            Self.event(96, #"{"address":"1.1.1.1:443"}"#, source: 18, sourceType: 24),
        ]))
        #expect(scan.violations == ["other 8.8.8.8:443 (event type 96 UDP_CONNECT)"])
        #expect(scan.routeLookups == ["other 1.1.1.1:443 (event type 96 UDP_CONNECT)"])
    }

    @Test func ownLocalAddressOnASilentProbeIsNotADestination() throws {
        // A Mac with IPv6 logs its own ULA/link-local address for the probe socket.
        let scan = try NetLogScan.scan(inNetLog: Self.silentUDP([
            Self.event(96, #"{"address":"[2001:4860:4860::8888]:443"}"#, source: 18, sourceType: 24),
            Self.event(97, #"{"address":"[fd12:3456::1]:51000"}"#, source: 18, sourceType: 24),
            Self.event(1, #"{"address":"[2001:4860:4860::8888]:443","local_address":"[fe80::1]:51000","source_address":"192.168.1.9"}"#,
                       source: 17, sourceType: 49),
        ]))
        #expect(scan.violations == [])
        #expect(scan.routeLookups == ["other [2001:4860:4860::8888]:443 (event type 96 UDP_CONNECT)",
                                      "other [2001:4860:4860::8888]:443 (event type 1 SOCKET_CONNECT)"])
    }

    @Test func localAddressOnASocketThatSendsStillCounts() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.netLog([
            Self.event(97, #"{"address":"192.168.1.9:51000"}"#, source: 40, sourceType: 24),
            Self.event(99, #"{"byte_count":30}"#, source: 40, sourceType: 24),
        ]))
        #expect(scan.violations == ["privateLAN 192.168.1.9:51000 (event type 97 UDP_LOCAL_ADDRESS)"])
    }

    @Test func userinfoIsStripped() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.netLog([
            Self.event(2, #"{"url":"http://user:pw@10.0.0.5:8080/x"}"#),
            Self.event(3, #"{"host":"user@10.0.0.6"}"#),
            Self.event(3, #"{"host":"user@127.0.0.1:80"}"#),
        ]))
        #expect(scan.violations == ["privateLAN http://user:pw@10.0.0.5:8080/x (event type 2 URL_REQUEST_START_JOB)",
                                    "privateLAN user@10.0.0.6 (event type 3 HOST_RESOLVER_MANAGER_REQUEST)"])
    }

    @Test func nonNetworkSchemesAreIgnoredUnderAnyKey() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.netLog([
            Self.event(3, #"{"host":"chrome://settings","address":"chrome-extension://abcdef/x","url":"devtools://devtools/x"}"#),
        ]))
        #expect(scan.violations == [])
    }

    @Test func peerAddressAndAddressListsAreScanned() throws {
        let scan = try NetLogScan.scan(inNetLog: Self.netLog([
            Self.event(1, #"{"peer_address":"10.1.1.1:443"}"#),
            Self.event(3, #"{"address_list":["127.0.0.1:80","192.168.0.9:80"]}"#),
        ]))
        #expect(scan.violations == ["privateLAN 10.1.1.1:443 (event type 1 SOCKET_CONNECT)",
                                    "privateLAN 192.168.0.9:80 (event type 3 HOST_RESOLVER_MANAGER_REQUEST)"])
    }

    @Test func truncatedNetLogStillParses() throws {
        let log = Self.netLog([Self.event(1, #"{"address":"10.0.0.5:80"}"#)], closed: false)
        #expect(try NetLogScan.violations(inNetLog: log) == ["privateLAN 10.0.0.5:80 (event type 1 SOCKET_CONNECT)"])
        let bare = Data(String(decoding: Self.netLog([Self.event(1, #"{"address":"127.0.0.1:1"}"#)], closed: false), as: UTF8.self)
            .dropLast(2).utf8)
        #expect(try NetLogScan.violations(inNetLog: bare) == [])
    }

    @Test func emptyEventsHaveNoViolations() throws {
        #expect(try NetLogScan.violations(inNetLog: Data(#"{"constants":{},"events":[]}"#.utf8)) == [])
        #expect(try NetLogScan.violations(inNetLog: Data(#"{"constants":{},"events":["#.utf8)) == [])
    }

    @Test func garbageThrows() {
        #expect(throws: (any Error).self) { try NetLogScan.violations(inNetLog: Data("not json".utf8)) }
    }

    // MARK: FrontmostProbe

    @Test func pollCollectsDistinctFrontmostIDs() async {
        let script = Mutex(["a", nil, "b", "a", "c", "b"])
        let calls = Mutex(0)
        let seen = await FrontmostProbe.poll(every: .milliseconds(1), provider: {
            script.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        }, until: {
            calls.withLock { $0 += 1; return $0 > 6 }
        })
        #expect(seen == ["a", "b", "c"])
    }

    @Test func parsesLsappinfoOutput() {
        #expect(FrontmostProbe.parseASN("ASN:0x0-0x12012:\n") == "ASN:0x0-0x12012:")
        #expect(FrontmostProbe.parseASN("\n") == nil)
        // Real `lsappinfo info -only bundleid` sample (macOS 27): the full record, bundleID quoted.
        let info = """
        [ NULL ]  ASN:0x0-0x12012: (in front)\u{20}
            bundleID="net.imput.helium"
            bundle path=[ NULL ]\u{20}
        """
        #expect(FrontmostProbe.parseBundleID(info) == "net.imput.helium")
        #expect(FrontmostProbe.parseBundleID(#""CFBundleIdentifier"="com.apple.finder""#) == "com.apple.finder")
        #expect(FrontmostProbe.parseBundleID("[ NULL ]  ASN:0x0-0x1: \n    bundleID=[ NULL ]") == nil)
    }

    // MARK: UnifiedLog

    @Test func predicateCombinesProcessPidsAndGrep() {
        let predicate = UnifiedLog.predicate(processes: ["usernoted"], pids: [12, 34], grep: ["Percolator Browser Host", "dev.percolator.browser-host"])
        #expect(predicate == #"(process == "usernoted" OR processID == 12 OR processID == 34) AND (eventMessage CONTAINS[c] "Percolator Browser Host" OR eventMessage CONTAINS[c] "dev.percolator.browser-host")"#)
        #expect(UnifiedLog.predicate(processes: [], pids: [5], grep: []) == "(processID == 5)")
        #expect(UnifiedLog.predicate(processes: ["a", "b"], pids: [], grep: ["x"]) == #"(process == "a" OR process == "b") AND (eventMessage CONTAINS[c] "x")"#)
    }

    @Test func btmPIDAttribution() {
        // Real btm form (macOS 27, trimmed).
        let line = "Df backgroundtaskmanagementd[566:117bc518] [com.apple.backgroundtaskmanagement:main] effectiveItemDispositionWithAuditToken: pid=64043, type=agent"
        #expect(UnifiedLog.line(line, namesPID: 64043))
        #expect(!UnifiedLog.line(line, namesPID: 6404))
        #expect(!UnifiedLog.line(line, namesPID: 566))
        #expect(UnifiedLog.line("pid=12 pid=7", namesPID: 7))
    }

    @Test func logLinesDropTheHeader() {
        let output = """
        Timestamp               Ty Process[PID:TID]
        2026-11-07 22:27:57.105 Df usernoted[700:12afde1c] [com.apple.unc:UserNotifications] removeAll for x

        """
        #expect(UnifiedLog.lines(output) == ["2026-11-07 22:27:57.105 Df usernoted[700:12afde1c] [com.apple.unc:UserNotifications] removeAll for x"])
    }

    // MARK: BTMSnapshot

    /// Real `sfltool dumpbtm` output (macOS 27, run as the user without root), trimmed: two UID sections, an app with
    /// an embedded item, the Percolator Dev app and its SMAppService agent.
    static let btmSample = """
    ========================
     Records for UID -2 : FFFFEEEE-DDDD-CCCC-BBBB-AAAAFFFFFFFE
    ========================

     ServiceManagement migrated: true
     LaunchServices registered: false

     Items:

     #1:
                     UUID: FD4AD027-2182-43D1-92FD-1ADF9B406B5F
                     Name: 1Password
          Team Identifier: 2BUA8C4S2C
                     Type: app (0x2)
              Disposition: [disabled, allowed, not notified] (0x2)
               Identifier: 2.com.1password.1password
                      URL: /Applications/1Password.app
               Generation: 74
        Bundle Identifier: com.1password.1password
      Embedded Item Identifiers:
        #1: 4.2BUA8C4S2C.com.1password.browser-helper

    ========================
     Records for UID 501 : 32A11013-07FB-4599-9852-AAA14DC00B3F
    ========================

     Items:

     #94:
                     UUID: 08DCC944-05B0-481A-8F7C-CF025D4FD3B5
                     Name: Percolator Dev
                     Type: app (0x2)
               Identifier: 2.com.butitworks.percolator.debug
                      URL: /Users/501/Library/Developer/Xcode/DerivedData/Percolator-x/Build/Products/Debug/Percolator Dev.app
               Generation: 227
        Bundle Identifier: com.butitworks.percolator.debug
                 Last Use: 2026-11-07 17:07:02Z

     #95:
                     UUID: 4DE217F4-2718-40A9-94FE-BEB9270D7C89
                     Name: percolatord
                     Type: agent (0x8)
              Disposition: [enabled, allowed, notified] (0xb)
               Identifier: 8.com.butitworks.percolator.daemon.debug
                      URL: Contents/Library/LaunchAgents/com.butitworks.percolator.daemon.debug.plist
          Executable Path: Contents/Helpers/percolatord
        Assoc. Bundle IDs: [ com.butitworks.percolator.debug ]
        Parent Identifier: 2.com.butitworks.percolator.debug

    """

    @Test func btmDumpListsItemKeysPerUID() {
        #expect(BTMSnapshot.parse(sfltoolDump: Self.btmSample) == [
            "-2/2.com.1password.1password", "501/2.com.butitworks.percolator.debug", "501/8.com.butitworks.percolator.daemon.debug",
        ])
        let agent = BTMSnapshot.items(sfltoolDump: Self.btmSample).last
        #expect(agent?.parent == "2.com.butitworks.percolator.debug")
        #expect(agent?.executablePath == "Contents/Helpers/percolatord")
        #expect(agent?.url == "Contents/Library/LaunchAgents/com.butitworks.percolator.daemon.debug.plist")
    }

    @Test(arguments: ["", "\n\n", "Error: Operation not permitted\n", "{\"items\": []}", "#1:\n   no identifier here\n", "#:\n Identifier: x\n"])
    func btmUnknownTextIsEmpty(_ text: String) {
        #expect(BTMSnapshot.parse(sfltoolDump: text).isEmpty)
    }

    @Test func btmAddedItemsExcuseOnlyTheTestAgentAndItsParent() {
        let label = "dev.percolator.test.launchagent.0a1b2c3d"
        let before = BTMSnapshot.parse(sfltoolDump: Self.btmSample)
        let after = BTMSnapshot.items(sfltoolDump: Self.btmSample + """

         #96:
                   Identifier: Unknown Developer
                         Type: developer (0x20)

         #97:
                   Identifier: 16.\(label)
                          URL: file:///Users/501/Library/LaunchAgents/\(label).plist
            Parent Identifier: Unknown Developer

         #98:
                   Identifier: 2.dev.percolator.browser-host
                          URL: /private/tmp/pla-0a1b2c3d/bin/Percolator Browser Host.app

        """)
        #expect(BTMSnapshot.unexplained(before: before, after: after, excusing: label) == ["501/2.dev.percolator.browser-host"])
        #expect(BTMSnapshot.unexplained(before: before, after: BTMSnapshot.items(sfltoolDump: Self.btmSample), excusing: label).isEmpty)
        // Another label excuses nothing of this one.
        #expect(BTMSnapshot.unexplained(before: before, after: after, excusing: "dev.percolator.test.launchagent.ffffffff").count == 3)
    }

    // MARK: ResponsibleProcess

    @Test func psRowsParseWithSpacesInTheCommand() {
        let output = """
          512 64043 /private/tmp/pla-0a1b2c3d/bin/Percolator Browser Host.app/Contents/MacOS/Percolator Browser Host
            1   512 /private/tmp/pla-0a1b2c3d/bin/percolatord
        garbage line
            0     1 /sbin/launchd
        """
        let rows = ResponsibleProcess.parse(psOutput: output)
        #expect(rows == [
            .init(ppid: 512, pid: 64043, command: "/private/tmp/pla-0a1b2c3d/bin/Percolator Browser Host.app/Contents/MacOS/Percolator Browser Host"),
            .init(ppid: 1, pid: 512, command: "/private/tmp/pla-0a1b2c3d/bin/percolatord"),
            .init(ppid: 0, pid: 1, command: "/sbin/launchd"),
        ])
        #expect(ResponsibleProcess.ancestors(of: 64043, in: rows) == [512, 1])
        #expect(ResponsibleProcess.ancestors(of: 512, in: rows) == [1])
        #expect(ResponsibleProcess.ancestors(of: 999, in: rows).isEmpty)
        #expect(ResponsibleProcess.parse(psOutput: "").isEmpty)
        #expect(ResponsibleProcess.parse(psOutput: "PPID PID COMM\n").isEmpty)
    }

    @Test func ancestorChainStopsOnACycle() {
        let rows = [ResponsibleProcess.Row(ppid: 20, pid: 10, command: "a"), .init(ppid: 10, pid: 20, command: "b")]
        #expect(ResponsibleProcess.ancestors(of: 10, in: rows) == [20])
    }

    @Test func responsibilityOfThisProcessIsKnown() {
        // The SPI exists and answers for a pid of ours without root (a positive pid: this process or the app that started
        // the run). Other pids' answers are SPI behaviour, checked only by the opt-in RealLaunchAgentTests.
        let responsible = ResponsibleProcess.responsiblePID(of: getpid())
        #expect(responsible.map { $0 > 0 } == true, "responsibility_get_pid_responsible_for_pid missing: the opt-in check can't run")
    }

    // MARK: LaunchAgentFixture

    /// Real `launchctl print gui/501/<label>` output (macOS 27), trimmed; nested dicts carry their own `state`/`ID`.
    static let printSample = """
    gui/501/com.butitworks.percolator.daemon.debug = {
    \tactive count = 1
    \tpath = (submitted by smd.349)
    \ttype = Submitted
    \tstate = running

    \tprogram identifier = Contents/Helpers/percolatord (mode: 2)
    \targuments = {
    \t\tpercolatord
    \t\t--menu-bar
    \t}

    \tenvironment = {
    \t\tXPC_SERVICE_NAME => com.butitworks.percolator.daemon.debug
    \t}

    \tdomain = gui/501 [100021]
    \truns = 2
    \tpid = 22292
    \tlast terminating signal = Terminated: 15

    \tresource coalition = {
    \t\tID = 56609
    \t\tstate = active
    \t}
    \tjob state = running
    }
    """

    @Test func launchctlPrintGivesTheTopLevelPidAndState() {
        #expect(LaunchAgentFixture.job(fromPrint: Self.printSample) == .init(pid: 22292, state: "running"))
        let notRunning = "gui/501/x = {\n\tresource coalition = {\n\t\tpid = 5\n\t\tstate = active\n\t}\n\tstate = not running\n}\n"
        #expect(LaunchAgentFixture.job(fromPrint: notRunning) == .init(pid: nil, state: "not running"))
        #expect(LaunchAgentFixture.job(fromPrint: "") == .init(pid: nil, state: nil))
        #expect(LaunchAgentFixture.job(fromPrint: "Bad request.\nCould not find service \"x\" in domain for user gui: 501\n")
                == .init(pid: nil, state: nil))
    }

    @Test func launchctlListMatchesTheLabelExactly() {
        let list = "PID\tStatus\tLabel\n22292\t0\tcom.butitworks.percolator.daemon.debug\n-\t0\tdev.percolator.test.launchagent.0a1b2c3d\n"
        #expect(LaunchAgentFixture.listed("dev.percolator.test.launchagent.0a1b2c3d", inList: list))
        #expect(!LaunchAgentFixture.listed("dev.percolator.test.launchagent.0a1b2c3", inList: list))
        #expect(!LaunchAgentFixture.listed("percolator", inList: list))
    }

    @Test(arguments: ["com.butitworks.percolator.daemon.debug", "dev.percolator.test.launchagent.", "dev.percolator.test.launchagent.xyz12345",
                      "dev.percolator.test.launchagent.0a1b2c3d4"])
    func fixtureRefusesAnyOtherLabel(_ label: String) throws {
        let dir = try TempDir()
        defer { dir.remove() }
        #expect(throws: LaunchAgentFixture.Failed.self) {
            try LaunchAgentFixture(label: label, daemon: URL(fileURLWithPath: "/bin/sleep"), home: dir.url.appending(path: "home"),
                                   agentsDirectory: dir.url)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path).isEmpty, "nothing written")
    }

    @Test func fixtureWritesThePlistItWillLoad() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let label = LaunchAgentFixture.uniqueLabel()
        let home = dir.url.appending(path: "home")
        let fixture = try LaunchAgentFixture(label: label, daemon: URL(fileURLWithPath: "/bin/sleep"), home: home, arguments: ["5"],
                                             agentsDirectory: dir.url)
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.plist), format: nil) as? [String: Any])
        #expect(fixture.plist.lastPathComponent == "\(label).plist")
        #expect(plist["Label"] as? String == label)
        #expect(plist["ProgramArguments"] as? [String] == ["/bin/sleep", "5"])
        #expect(plist["EnvironmentVariables"] as? [String: String] == ["PERCOLATOR_HOME": home.path])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["KeepAlive"] == nil)
        #expect(plist["StandardErrorPath"] as? String == dir.url.appending(path: "agent-stderr.log").path)
        #expect(fixture.target == "gui/\(getuid())/\(label)")
        // Never loaded: bootout is a no-op that still removes the plist, and can repeat.
        #expect(try await fixture.bootout() == false)
        #expect(!FileManager.default.fileExists(atPath: fixture.plist.path))
        #expect(try await fixture.bootout() == false)
    }

    @Test func keepAliveFixtureRespawnsOnlyAFailedExit() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let fixture = try LaunchAgentFixture(label: LaunchAgentFixture.uniqueLabel(), daemon: URL(fileURLWithPath: "/bin/sleep"),
                                             home: dir.url.appending(path: "home"), keepAlive: true, agentsDirectory: dir.url)
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.plist), format: nil) as? [String: Any])
        #expect(plist["KeepAlive"] as? [String: Bool] == ["SuccessfulExit": false])
        #expect(plist["ThrottleInterval"] as? Int == 2)
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(try await fixture.bootout() == false)
    }

    /// The KeepAlive rig (`RealLaunchAgentTests`) checks the app's own policy: the keys `embed-daemon.sh` writes into
    /// the shipped LaunchAgent plist must equal the fixture's.
    @Test func keepAliveFixtureMatchesTheAppsLaunchAgent() throws {
        let app = try Self.appLaunchAgent()
        let dir = try TempDir()
        defer { dir.remove() }
        let fixture = try LaunchAgentFixture(label: LaunchAgentFixture.uniqueLabel(), daemon: URL(fileURLWithPath: "/bin/sleep"),
                                             home: dir.url.appending(path: "home"), keepAlive: true, agentsDirectory: dir.url)
        let ours = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.plist), format: nil) as? [String: Any])
        for key in ["KeepAlive", "ThrottleInterval", "RunAtLoad"] {
            let theirs = app[key] as? NSObject, mine = ours[key] as? NSObject
            #expect(theirs != nil && theirs == mine, "\(key): app \(String(describing: app[key])), fixture \(String(describing: ours[key]))")
        }
    }

    /// #644: unspecified, launchd applies "light resource limits" (CPU and I/O throttled) to the daemon, so every UI
    /// request queued behind the builds its agents started. Interactive lifts them and outranks agent work, which
    /// runs at default (#1576). The built bundle's copy: the Mac app's `IsolationTests`.
    @Test func theAppsLaunchAgentRunsTheDaemonAsInteractive() throws {
        #expect(try Self.appLaunchAgent()["ProcessType"] as? String == "Interactive")
    }

    /// The LaunchAgent plist `embed-daemon.sh` writes (its `<<PLIST` heredoc; no shell variables in the keys read).
    static func appLaunchAgent() throws -> [String: Any] {
        let script = try String(contentsOf: RealBrowserHostTests.repo.appending(path: "apps/mac/Scripts/embed-daemon.sh"), encoding: .utf8)
        let body = try #require(script.components(separatedBy: "<<PLIST\n").dropFirst().first?.components(separatedBy: "\nPLIST\n").first,
                                "no <<PLIST heredoc in embed-daemon.sh")
        return try #require(try PropertyListSerialization.propertyList(from: Data(body.utf8), format: nil) as? [String: Any])
    }

    // MARK: SignatureLog

    static func signatureLine(_ process: String, _ pid: pid_t, _ message: String = "MacOS error: -67030") -> String {
        "2026-11-07 23:25:08.049 Df \(process)[\(pid):12ea4611] [com.apple.securityd:security_exception] \(message)"
    }

    @Test func singleHostMinus67030IsBenign() {
        // Real line (macOS 27, CEF 156, under the LaunchAgent run).
        let line = Self.signatureLine("Percolator Browser Host", 50164)
        let verdict = SignatureLog.classify(lines: [line], daemonPID: 49837, hostPIDs: [50164, 50170])
        #expect(verdict == .init(failures: [], benign: [line]))
        #expect(SignatureLog.classify(lines: [], daemonPID: 49837, hostPIDs: [50164]) == .init())
    }

    @Test func minus67030FromTheDaemonFails() {
        let verdict = SignatureLog.classify(lines: [Self.signatureLine("percolatord", 49837)], daemonPID: 49837, hostPIDs: [50164])
        #expect(verdict.benign.isEmpty)
        #expect(verdict.failures.count == 1)
        #expect(verdict.failures.first?.contains("percolatord 49837") == true)
    }

    @Test(arguments: [LaunchEffectsTests.signatureLine("Other App", 777), "MacOS error: -67030 with no process field",
                      LaunchEffectsTests.signatureLine("x", 0)])
    func minus67030FromAForeignOrUnknownPidFails(_ line: String) {
        let verdict = SignatureLog.classify(lines: [line], daemonPID: 49837, hostPIDs: [50164])
        #expect(verdict.benign.isEmpty)
        #expect(verdict.failures.count == 1)
    }

    @Test func overTheBoundFails() {
        let lines = (0..<6).map { Self.signatureLine("Percolator Browser Host Helper", 50170 + pid_t($0 % 2)) }
        let verdict = SignatureLog.classify(lines: lines, daemonPID: 1, hostPIDs: [50170, 50171])
        #expect(verdict.benign.count == 6)
        #expect(verdict.failures.count == 1)
        #expect(verdict.failures.first?.contains("bound 5") == true)
        #expect(SignatureLog.classify(lines: Array(lines.prefix(5)), daemonPID: 1, hostPIDs: [50170, 50171]).failures.isEmpty)
    }

    @Test func otherSignatureErrorsFailEvenFromTheHost() {
        let verdict = SignatureLog.classify(lines: [Self.signatureLine("Percolator Browser Host", 50164, "Code Signature Invalid")],
                                            daemonPID: 1, hostPIDs: [50164])
        #expect(verdict.benign.isEmpty)
        #expect(verdict.failures.count == 1)
    }

    @Test func pidOfACompactLine() {
        #expect(SignatureLog.pid(ofLine: Self.signatureLine("Percolator Browser Host", 50164)) == 50164)
        #expect(SignatureLog.pid(ofLine: "no bracket") == nil)
        #expect(SignatureLog.pid(ofLine: "x[123") == nil)
        #expect(SignatureLog.pid(ofLine: "x[abc:1]") == nil)
    }

    // MARK: LaunchPlist

    /// A fake host app in `dir`: host Info.plist `host` (nil = none), one helper per `helpers` entry.
    static func fakeApp(in dir: URL, host: [String: Any]?, helpers: [String: [String: Any]]) throws -> URL {
        let app = dir.appending(path: "Percolator Browser Host.app", directoryHint: .isDirectory)
        func write(_ plist: [String: Any], to contents: URL) throws {
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        }
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/Frameworks"), withIntermediateDirectories: true)
        if let host { try write(host, to: app.appending(path: "Contents")) }
        for (name, plist) in helpers { try write(plist, to: app.appending(path: "Contents/Frameworks/\(name).app/Contents")) }
        return app
    }

    @Test func launchPlistAcceptsTheShippedKeys() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let app = try Self.fakeApp(in: dir.url, host: ["LSBackgroundOnly": true],
                                   helpers: ["H": ["LSUIElement": true], "H (GPU)": ["LSUIElement": true]])
        #expect(LaunchPlist.violations(app: app).isEmpty)
    }

    @Test func launchPlistNamesAMissingKeyAndItsBundle() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let app = try Self.fakeApp(in: dir.url, host: ["CFBundleIdentifier": "x"], helpers: ["H (GPU)": [:], "H": ["LSUIElement": true]])
        #expect(LaunchPlist.violations(app: app) == [
            "Percolator Browser Host.app: LSBackgroundOnly missing (must be true)",
            "H (GPU).app: LSUIElement missing (must be true)",
        ])
    }

    @Test func launchPlistFailsAFalseValue() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let app = try Self.fakeApp(in: dir.url, host: ["LSBackgroundOnly": false], helpers: ["H": ["LSUIElement": false]])
        let failures = LaunchPlist.violations(app: app)
        #expect(failures.count == 2)
        #expect(failures.first?.hasPrefix("Percolator Browser Host.app: LSBackgroundOnly is") == true)
        #expect(failures.last?.hasPrefix("H.app: LSUIElement is") == true)
    }

    @Test func launchPlistFailsWithoutAPlistOrHelpers() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let app = try Self.fakeApp(in: dir.url, host: nil, helpers: [:])
        let failures = LaunchPlist.violations(app: app)
        #expect(failures.count == 2)
        #expect(failures.first?.contains("no readable Info.plist") == true)
        #expect(failures.last?.contains("no helper app") == true)
    }

    // MARK: RunAttribution

    @Test func runAttributionFailsRunLinesAlwaysAndNamesOnlyWithoutAnotherHost() {
        // Real usernoted line shape (macOS 27, notification-centre replacement removed): bundle id + clone path, no pid.
        let named = "usernoted[700:12bdde0e] [com.apple.unc:application] Sending request for permission for dev.percolator.browser-host"
        let marked = "backgroundtaskmanagementd[400:1] registerItem url=/tmp/run-1/x"
        let pid = "backgroundtaskmanagementd[400:1] effectiveItemDisposition: pid=5123"
        let other = "backgroundtaskmanagementd[400:1] bundleIdentifier:<private> pid=51234"
        let names = ["dev.percolator.browser-host"]
        let alone = RunAttribution.split([named, marked, pid, other], markers: ["/tmp/run-1"], pids: [5123], names: names, foreignHosts: [])
        #expect(alone == .init(failing: [named, marked, pid], unattributed: []))
        let shared = RunAttribution.split([named, marked, pid, other], markers: ["/tmp/run-1"], pids: [5123], names: names, foreignHosts: [9])
        #expect(shared == .init(failing: [marked, pid], unattributed: [named]))
    }

    // MARK: LaunchEffectsTool

    // The timeout runs on an injected clock (#461): no wall-clock bound. `sleep 30` exiting on its own (status 0) instead
    // of SIGTERM means the timeout never fired.

    @Test func timeoutTerminatesTheTool() async throws {
        let clock = ManualClock()
        let run = Task { try await LaunchEffectsTool.run("/bin/sleep", ["30"], timeout: .milliseconds(500), clock: clock) }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(499))
        #expect(clock.sleeperCount == 1, "not before its time")
        clock.advance(by: .milliseconds(1))
        let result = try #require(try await untilCancelled(run))
        #expect(result.status == SIGTERM, "not terminated by the timeout")
    }

    @Test func aToolFinishingFirstIsUntouchedAndItsTimerEnds() async throws {
        let clock = ManualClock()
        let quick = try await LaunchEffectsTool.run("/bin/echo", ["hi"], timeout: .seconds(3600), clock: clock)
        #expect(quick.output == "hi\n" && quick.status == 0)
        #expect(await waitFor { clock.sleeperCount == 0 }, "the timer is cancelled once the tool is done")
    }

    /// Cancelling the caller kills the tool rather than waiting for it (the test's time limit then ends a hung tool).
    @Test func cancellingTheCallerKillsTheTool() async throws {
        let clock = ManualClock()
        let run = Task { try await LaunchEffectsTool.run("/bin/sleep", ["30"], timeout: .seconds(3600), clock: clock) }
        await clock.waitForSleepers(1) // running
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await untilCancelled(run) }
    }

    // MARK: withAgent teardown (scripted launchctl, no launchd job)

    /// A fake `launchctl` recording its calls in `dir/calls`: `bootstrap` loads (fails while `dir/fail-bootstrap`
    /// exists), `bootout` unloads, `print` answers only while loaded.
    static func fakeLaunchctl(in dir: URL) throws -> String {
        let script = dir.appending(path: "launchctl")
        try FakeExecutable.install("""
        #!/bin/sh
        base=${0%/*}
        echo "$@" >> "$base/calls"
        case "$1" in
          bootstrap) [ -f "$base/fail-bootstrap" ] && { echo 'Bootstrap failed: 5: Input/output error' >&2; exit 5; }
                     touch "$base/loaded"; exit 0 ;;
          bootout) rm -f "$base/loaded"; exit 0 ;;
          print) [ -f "$base/loaded" ] || exit 113; printf 'gui/501/x = {\\n\\tstate = running\\n}\\n'; exit 0 ;;
        esac
        exit 64
        """, at: script)
        return script.path
    }

    struct BodyFailed: Error {}

    static func runTeardownCase(failBootstrap: Bool) async throws -> (calls: [String], dir: TempDir) {
        let dir = try TempDir()
        let agents = dir.url.appending(path: "agents", directoryHint: .isDirectory)
        let app = dir.url.appending(path: "Fake.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        if failBootstrap { FileManager.default.createFile(atPath: dir.url.appending(path: "fail-bootstrap").path, contents: nil) }
        let launchctl = try fakeLaunchctl(in: dir.url)
        await #expect(throws: (any Error).self) {
            try await RealLaunchAgentTests.withAgent(daemon: URL(fileURLWithPath: "/bin/sleep"), app: app, launchctl: launchctl,
                                                     agentsDirectory: agents) { agent in
                #expect(await agent.fixture.isLoaded())
                throw BodyFailed()
            }
        }
        let calls = (try? String(contentsOf: dir.url.appending(path: "calls"), encoding: .utf8))?
            .split(separator: "\n").map(String.init) ?? []
        #expect(try FileManager.default.contentsOfDirectory(atPath: agents.path).isEmpty, "plist left behind")
        if let bootstrap = calls.first(where: { $0.hasPrefix("bootstrap ") }),
           let label = bootstrap.split(separator: "/").last?.replacingOccurrences(of: ".plist", with: "") {
            #expect(!FileManager.default.fileExists(atPath: "/tmp/pla-\(label.suffix(8))"), "run dir left behind")
        } else {
            Issue.record("withAgent never bootstrapped: \(calls)")
        }
        return (calls, dir)
    }

    @Test func withAgentBootsOutAndCleansUpWhenTheBodyThrows() async throws {
        let (calls, dir) = try await Self.runTeardownCase(failBootstrap: false)
        defer { dir.remove() }
        #expect(calls.contains { $0.hasPrefix("bootout gui/\(getuid())/\(LaunchAgentFixture.labelPrefix)") }, "\(calls)")
        #expect(!FileManager.default.fileExists(atPath: dir.url.appending(path: "loaded").path), "left loaded")
    }

    @Test func withAgentCleansUpWhenBootstrapFails() async throws {
        let (calls, dir) = try await Self.runTeardownCase(failBootstrap: true)
        defer { dir.remove() }
        #expect(!calls.contains { $0.hasPrefix("bootout ") }, "nothing loaded, nothing to boot out: \(calls)")
    }
}
