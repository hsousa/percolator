import Foundation
import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct SimDestinationTests {
    static let iPhone = "platform=iOS Simulator,name=iPhone 17 Pro"

    func requests(_ destination: String, action: String = "test") -> [SimDestination.Request] {
        SimDestination.requests(command: ["/usr/bin/xcodebuild", action, "-destination", destination])
    }

    @Test(arguments: ["test", "test-without-building"])
    func deviceActionsRewriteANameDestination(action: String) {
        #expect(requests(Self.iPhone, action: action) == [.init(index: 3, name: "iPhone 17 Pro", os: nil)])
    }

    @Test(arguments: ["build", "build-for-testing", "archive", "clean"])
    func otherActionsAreUntouched(action: String) {
        #expect(requests(Self.iPhone, action: action).isEmpty)
    }

    @Test func infoFlagsAndOtherToolsAreUntouched() {
        #expect(SimDestination.requests(command: ["xcodebuild", "test", "-showBuildSettings", "-destination", Self.iPhone]).isEmpty)
        #expect(SimDestination.requests(command: ["swift", "test", "-destination", Self.iPhone]).isEmpty)
        #expect(SimDestination.requests(command: []).isEmpty)
        #expect(SimDestination.requests(command: ["xcodebuild", "test", "-destination"]).isEmpty, "no value")
        #expect(SimDestination.requests(command: ["xcodebuild", "test", "-destination=\(Self.iPhone)"]).isEmpty, "xcodebuild ignores this form")
    }

    @Test func behindXcrunTheIndexIsInTheWholeCommand() {
        let command = ["/usr/bin/xcrun", "--sdk", "iphonesimulator", "xcodebuild", "test", "-destination", Self.iPhone]
        #expect(SimDestination.requests(command: command).map(\.index) == [6])
    }

    @Test(arguments: [
        "platform=iOS Simulator,id=ABC", "platform=iOS Simulator,id=ABC,name=iPhone 17 Pro",
        "platform=iOS Simulator,name=iPhone 17 Pro,id=ABC", "platform=iOS Simulator", "platform=iOS Simulator,name=",
        "platform=iOS,name=My iPhone", "platform=tvOS Simulator,name=Apple TV", "platform=macOS", "name=iPhone 17 Pro",
        "generic/platform=iOS Simulator", "",
    ])
    func untouchedDestinations(destination: String) {
        #expect(requests(destination).isEmpty)
    }

    @Test func spacesAroundSeparatorsAreTrimmed() {
        #expect(requests(" platform = iOS Simulator , name = iPhone 17 Pro , OS = 27.0 ")
            == [.init(index: 3, name: "iPhone 17 Pro", os: "27.0")])
    }

    @Test func latestOSIsNoSpec() {
        #expect(requests(Self.iPhone + ",OS=latest").first?.os == nil)
        #expect(requests(Self.iPhone + ",OS=26.2").first?.os == "26.2")
    }

    @Test func everyDestinationIsItsOwnRequest() {
        let command = ["xcodebuild", "-destination", Self.iPhone, "-destination", "platform=iOS Simulator,name=iPad Air", "test"]
        #expect(SimDestination.requests(command: command).map(\.name) == ["iPhone 17 Pro", "iPad Air"])
        #expect(SimDestination.requests(command: command).map(\.index) == [2, 4])
    }

    @Test func rewritingReplacesOnlyTheNamedValuesAndDropsOtherKeys() {
        let command = ["xcodebuild", "-destination", Self.iPhone + ",OS=27.0,arch=arm64", "-destination", "platform=macOS", "test"]
        #expect(SimDestination.rewritten(command, udids: [2: "U-1"])
            == ["xcodebuild", "-destination", "platform=iOS Simulator,id=U-1", "-destination", "platform=macOS", "test"])
        #expect(SimDestination.rewritten(command, udids: [:]) == command)
    }

    @Test func checkoutNeedsAnAbsoluteExistingDirectory() {
        let exists: (String) -> Bool = { $0 == "/code/wt-1" }
        func checkout(_ environment: [String: String]) -> SimDestination.Checkout? {
            SimDestination.checkout(environment: environment, isDirectory: exists)
        }
        let good = ["XCSLOT_CHECKOUT": "/code/wt-1", "XCSLOT_CHECKOUT_LABEL": "app-wt-1"]
        #expect(checkout(good) == .init(path: "/code/wt-1", label: "app-wt-1"))
        #expect(checkout(["XCSLOT_CHECKOUT": "/code/wt-1"])?.label == "wt-1")
        #expect(checkout(["XCSLOT_CHECKOUT": "/code/wt-1", "XCSLOT_CHECKOUT_LABEL": ""])?.label == "wt-1")
        #expect(checkout([:]) == nil)
        #expect(checkout(["XCSLOT_CHECKOUT": ""]) == nil)
        #expect(checkout(["XCSLOT_CHECKOUT": "wt-1"]) == nil)
        #expect(checkout(["XCSLOT_CHECKOUT": "/code/gone"]) == nil)
        #expect(checkout(good.merging(["XCSLOT_SIM_ISOLATION": "0"]) { $1 }) == nil)
        #expect(checkout(good.merging(["XCSLOT_DISABLE": "1"]) { $1 }) == nil)
        #expect(checkout(good.merging(["XCSLOT_SIM_ISOLATION": "1"]) { $1 }) != nil)
    }

    /// #1011: outside Percolator (no `XCSLOT_CHECKOUT`) the run's git checkout is the checkout; a set but unusable
    /// value never falls back, and the switches still turn it off.
    @Test func withoutTheVariableTheGitCheckoutIsTheCheckout() {
        let exists: (String) -> Bool = { $0 == "/code/app" || $0 == "/code/wt-1" }
        func checkout(_ environment: [String: String]) -> SimDestination.Checkout? {
            SimDestination.checkout(environment: environment, isDirectory: exists, gitCheckout: "/code/app")
        }
        #expect(checkout([:]) == .init(path: "/code/app", label: "app"))
        #expect(checkout(["XCSLOT_CHECKOUT": ""]) == .init(path: "/code/app", label: "app"))
        #expect(checkout(["XCSLOT_CHECKOUT_LABEL": "mine"])?.label == "mine")
        #expect(checkout(["XCSLOT_CHECKOUT": "/code/wt-1"])?.path == "/code/wt-1")
        #expect(checkout(["XCSLOT_CHECKOUT": "/code/gone"]) == nil)
        #expect(checkout(["XCSLOT_SIM_ISOLATION": "0"]) == nil)
        #expect(checkout(["XCSLOT_DISABLE": "1"]) == nil)
        #expect(SimDestination.checkout(environment: [:], isDirectory: exists, gitCheckout: nil) == nil)
    }

    @Test func labelIsSanitizedAndCut() {
        #expect(SimDestination.label("My App_é.wt-1") == "My-App---wt-1")
        #expect(SimDestination.label(String(repeating: "a", count: 50)) == String(repeating: "a", count: 40))
        // The worktree folder at the end is what tells checkouts apart: a long label loses its middle.
        let long = String(repeating: "p", count: 45)
        #expect(SimDestination.label(long + "-wt-1") == String(repeating: "p", count: 35) + "-wt-1")
        #expect(SimDestination.label(long + "-wt-1") != SimDestination.label(long + "-wt-2"))
        #expect(SimDestination.privateName(prefix: "ptr-", label: "app-wt-1", name: "iPhone 17 Pro") == "ptr-app-wt-1-iPhone 17 Pro")
    }

    /// ADR 0030: standalone xcslot names its own; a Percolator daemon passes its home's.
    @Test func thePrefixComesFromTheEnvironmentElseXcslots() {
        #expect(SimDestination.prefix(environment: [:]) == "xcslot-")
        #expect(SimDestination.prefix(environment: ["XCSLOT_SIM_PREFIX": ""]) == "xcslot-")
        #expect(SimDestination.prefix(environment: ["XCSLOT_SIM_PREFIX": "ptr-dev-"]) == "ptr-dev-")
        #expect(SimDestination.privateNames(prefix: "ptr-dev-", label: "a", name: "p", worktree: "/wt")[0] == "ptr-dev-a-p")
        #expect(SimDestination.privateNames(prefix: "ptr-dev-", label: "a", name: "p", worktree: "/wt")[1].hasPrefix("ptr-dev-a-p-"))
    }

    @Test func messages() {
        #expect(WaitMessage.simRewritten(name: "iPhone 17", udid: "U", privateName: "ptr-a-iPhone 17")
            == "xcslot: name=iPhone 17 -> id=U (ptr-a-iPhone 17)")
        #expect(WaitMessage.simSkipped("why") == "xcslot: simulator isolation skipped: why")
    }
}
