import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct DevicePlanTests {
    let xcb = "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"

    @Test func testWithIdDestinationIsLeased() {
        #expect(DevicePlan.udids(command: [xcb, "-scheme", "App", "test", "-destination", "platform=iOS Simulator,id=ABC-1"]) == ["ABC-1"])
        #expect(DevicePlan.udids(command: ["xcodebuild", "test-without-building", "-destination", "id=ABC-1"]) == ["ABC-1"])
        #expect(DevicePlan.udids(command: ["xcodebuild", "-destination", " id = abc-1 ", "test"]) == ["ABC-1"], "trimmed, upper-cased")
    }

    @Test func severalDestinationsAreSortedAndDeduplicated() {
        let command = ["xcodebuild", "test", "-destination", "id=ZZZ", "-destination", "platform=iOS Simulator,id=AAA", "-destination", "id=zzz"]
        #expect(DevicePlan.udids(command: command) == ["AAA", "ZZZ"])
    }

    @Test func buildsNameDestinationsAndOtherToolsAreNotLeased() {
        #expect(DevicePlan.udids(command: ["xcodebuild", "build", "-destination", "id=A"]).isEmpty)
        #expect(DevicePlan.udids(command: ["xcodebuild", "build-for-testing", "-destination", "id=A"]).isEmpty)
        #expect(DevicePlan.udids(command: ["xcodebuild", "test", "-destination", "platform=iOS Simulator,name=iPhone 17"]).isEmpty)
        #expect(DevicePlan.udids(command: ["xcodebuild", "test", "-destination", "platform=macOS,arch=arm64,id=00008112-AB"]).isEmpty, "host Mac")
        #expect(DevicePlan.udids(command: ["xcodebuild", "test", "-destination", "platform=macOS,variant=Mac Catalyst,id=M"]).isEmpty)
        #expect(DevicePlan.udids(command: ["xcodebuild", "test", "-showdestinations", "-destination", "id=A"]).isEmpty)
        #expect(DevicePlan.udids(command: ["swift", "test", "-destination", "id=A"]).isEmpty)
        #expect(DevicePlan.udids(command: ["/usr/bin/xcrun", "xcodebuild", "test", "-destination", "id=A"]) == ["A"])
        // xcrun's own `-n` (no cache) is not xcodebuild's `-n` (dry run).
        #expect(DevicePlan.udids(command: ["xcrun", "-n", "--sdk", "iphonesimulator", "xcodebuild", "test", "-destination", "id=A"]) == ["A"])
        #expect(DevicePlan.udids(command: ["xcrun", "--find", "xcodebuild", "test", "-destination", "id=A"]).isEmpty)
        #expect(DevicePlan.udids(command: ["xcrun", "simctl", "spawn", "xcodebuild", "test", "-destination", "id=A"]).isEmpty)
        #expect(DevicePlan.udids(command: ["xcodebuild", "test", "-destination"]).isEmpty, "missing value")
        #expect(DevicePlan.udids(command: ["xcodebuild", "test", "-destination", "id=../../etc", "-destination", "id="]).isEmpty)
        #expect(DevicePlan.udids(command: []).isEmpty)
    }

    @Test func heldDevicesAreSkipped() {
        let command = ["xcodebuild", "test", "-destination", "id=A", "-destination", "id=B"]
        #expect(DevicePlan.toLease(command: command, environment: ["XCSLOT_DEVICES": "A:B"]).isEmpty)
        #expect(DevicePlan.toLease(command: command, environment: ["XCSLOT_DEVICES": "a"]) == ["B"])
        #expect(DevicePlan.toLease(command: command, environment: [:]) == ["A", "B"])
    }

    @Test func childEnvironmentValueIsTheSortedUnion() {
        #expect(DevicePlan.environmentValue(inherited: "C:A", adding: ["B", "A"]) == "A:B:C")
        #expect(DevicePlan.environmentValue(inherited: nil, adding: ["B"]) == "B")
        #expect(DevicePlan.environmentValue(inherited: "", adding: ["B"]) == "B")
    }

    @Test func waitLines() {
        let now = Date(timeIntervalSince1970: 10_000)
        let claim = DeviceClaim(udid: "A", pid: 42, label: "xcodebuild test", project: "snout", worktree: "/r/snt-2", since: now.addingTimeInterval(-360))
        #expect(WaitMessage.deviceWaiting(udid: "A", holder: claim, now: now) == #"xcslot: waiting for device A (held by snout/snt-2 "xcodebuild test" pid 42, 6m)"#)
        #expect(WaitMessage.deviceWaiting(udid: "A", holder: nil, now: now) == "xcslot: waiting for device A (held by unknown)")
        #expect(
            WaitMessage.deviceGaveUp(udid: "A", holder: claim, after: .seconds(60), now: now)
                == #"xcslot: gave up after 1m waiting for device A (held by snout/snt-2 "xcodebuild test" pid 42, 6m)"#
        )
    }
}
