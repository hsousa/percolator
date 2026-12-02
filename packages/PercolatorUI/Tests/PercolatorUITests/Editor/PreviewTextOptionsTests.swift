import Foundation
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct PreviewTextOptionsTests {
    private func defaults() -> UserDefaults {
        let name = "PreviewTextOptionsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func aTabStartsDetectedAndWrappingByThePreference() {
        let defaults = defaults()
        #expect(PreviewTextOptions(defaults: defaults).wraps(tab: "h:1", path: "a.swift") == PreviewTextOptions.wrapDefault)
        defaults.set(false, forKey: PreviewTextOptions.wrapDefaultKey)
        let options = PreviewTextOptions(defaults: defaults)
        #expect(options.language(tab: "h:1", path: "a.swift") == .detected)
        #expect(options.wraps(tab: "h:1", path: "a.swift") == false, "the stored preference")
    }

    @Test func eachTabKeepsItsOwnChoicesAcrossRelaunch() {
        let defaults = defaults()
        let options = PreviewTextOptions(defaults: defaults)
        options.setLanguage(.plain, tab: "h:1", path: "a.swift")
        options.setWraps(false, tab: "h:1", path: "a.swift")
        options.setLanguage(.language("python"), tab: "h:2", path: "b.txt")

        let relaunched = PreviewTextOptions(defaults: defaults)
        #expect(relaunched.language(tab: "h:1", path: "a.swift") == .plain)
        #expect(relaunched.wraps(tab: "h:1", path: "a.swift") == false)
        #expect(relaunched.language(tab: "h:2", path: "b.txt") == .language("python"))
        #expect(relaunched.wraps(tab: "h:2", path: "b.txt") == PreviewTextOptions.wrapDefault, "wrap never set on it")
        #expect(relaunched.language(tab: "h:3", path: "a.swift") == .detected, "another tab of the same file")
    }

    @Test func wrapSetOnATabNoLongerFollowsThePreference() async {
        let defaults = defaults()
        let options = PreviewTextOptions(defaults: defaults)
        options.setWraps(true, tab: "h:1", path: "a.swift")
        defaults.set(false, forKey: PreviewTextOptions.wrapDefaultKey)
        #expect(await waitUntil { !options.wraps(tab: "h:2", path: "a.swift") })
        #expect(options.wraps(tab: "h:1", path: "a.swift"))
    }

    @Test func anEntryForAnotherPathIsAnotherFiles() {
        let options = PreviewTextOptions(defaults: defaults())
        options.setLanguage(.plain, tab: "h:1", path: "a.swift")
        #expect(options.language(tab: "h:1", path: "b.swift") == .detected)
        options.setWraps(false, tab: "h:1", path: "b.swift")
        #expect(options.language(tab: "h:1", path: "b.swift") == .detected, "the old file's choice doesn't carry over")
        #expect(options.language(tab: "h:1", path: "a.swift") == .detected, "replaced by the new file's entry")
    }

    @Test func onlyTheNewestTabsAreKept() {
        let defaults = defaults()
        let options = PreviewTextOptions(defaults: defaults)
        for index in 0 ... PreviewTextOptions.limit {
            options.setLanguage(.plain, tab: "h:\(index)", path: "a.swift")
        }
        let relaunched = PreviewTextOptions(defaults: defaults)
        #expect(relaunched.language(tab: "h:0", path: "a.swift") == .detected, "the oldest aged out")
        #expect(relaunched.language(tab: "h:1", path: "a.swift") == .plain)
        #expect(relaunched.language(tab: "h:\(PreviewTextOptions.limit)", path: "a.swift") == .plain)
    }

    @Test func touchingATabMakesItTheNewest() {
        let options = PreviewTextOptions(defaults: defaults())
        options.setLanguage(.plain, tab: "h:old", path: "a.swift")
        for index in 1 ..< PreviewTextOptions.limit { options.setLanguage(.plain, tab: "h:\(index)", path: "a.swift") }
        options.setWraps(false, tab: "h:old", path: "a.swift")
        options.setLanguage(.plain, tab: "h:last", path: "a.swift")
        #expect(options.language(tab: "h:old", path: "a.swift") == .plain)
        #expect(options.language(tab: "h:1", path: "a.swift") == .detected)
    }

    @Test func anOpenTabTouchedStaysAmongTheNewest() {
        let defaults = defaults()
        let options = PreviewTextOptions(defaults: defaults)
        options.setLanguage(.plain, tab: "h:open", path: "a.swift")
        for index in 1 ..< PreviewTextOptions.limit { options.setLanguage(.plain, tab: "h:\(index)", path: "a.swift") }
        options.touch(tab: "h:open", path: "a.swift")
        options.touch(tab: "h:none", path: "a.swift")
        options.setLanguage(.plain, tab: "h:last", path: "a.swift")
        let relaunched = PreviewTextOptions(defaults: defaults)
        #expect(relaunched.language(tab: "h:open", path: "a.swift") == .plain, "the shown tab kept its choice")
        #expect(relaunched.language(tab: "h:1", path: "a.swift") == .detected, "the oldest untouched one went")
        #expect(relaunched.language(tab: "h:none", path: "a.swift") == .detected, "touching adds no entry")
    }

    @Test func thePreferenceChangingIsObserved() async {
        let defaults = defaults()
        let options = PreviewTextOptions(defaults: defaults)
        #expect(options.wrapsByDefault == PreviewTextOptions.wrapDefault)
        defaults.set(!PreviewTextOptions.wrapDefault, forKey: PreviewTextOptions.wrapDefaultKey)
        #expect(await waitUntil { options.wrapsByDefault == !PreviewTextOptions.wrapDefault })
        #expect(options.wraps(tab: "h:1", path: "a.swift") == !PreviewTextOptions.wrapDefault)
    }

    @Test func unreadableStorageStartsEmpty() {
        let defaults = defaults()
        defaults.set(Data("not json".utf8), forKey: PreviewTextOptions.storageKey)
        let options = PreviewTextOptions(defaults: defaults)
        #expect(options.language(tab: "h:1", path: "a.swift") == .detected)
        options.setLanguage(.plain, tab: "h:1", path: "a.swift")
        #expect(PreviewTextOptions(defaults: defaults).language(tab: "h:1", path: "a.swift") == .plain)
    }

    @Test func inMemoryOptionsKeepNothing() {
        let options = PreviewTextOptions(defaults: nil)
        options.setLanguage(.plain, tab: "h:1", path: "a.swift")
        #expect(options.language(tab: "h:1", path: "a.swift") == .plain)
        #expect(options.wraps(tab: "h:1", path: "a.swift") == PreviewTextOptions.wrapDefault)
    }
}

@Suite(.timeLimit(.minutes(1))) struct PreviewLanguageMenuTests {
    @Test func detectedFirstThenPlainTextThenEveryLanguageWithTheCurrentChecked() {
        let menu = PreviewLanguageMenu(path: "Sources/a.swift", choice: .detected)
        #expect(menu.detectedTitle == "Detected: Swift")
        #expect(menu.items.first == .init(language: nil, title: "Plain Text", isCurrent: false))
        #expect(menu.items.dropFirst().map(\.language) == Languages.all.sorted {
            (Languages.label(for: $0) ?? $0).localizedStandardCompare(Languages.label(for: $1) ?? $1) == .orderedAscending
        })
        #expect(menu.items.filter(\.isCurrent).map(\.language) == ["swift"])
        #expect(menu.title == "Swift")
        #expect(menu.language == "swift")
    }

    @Test func plainTextHighlightsNothing() {
        let menu = PreviewLanguageMenu(path: "a.swift", choice: .plain)
        #expect(menu.language == nil)
        #expect(menu.title == "Plain Text")
        #expect(menu.items.filter(\.isCurrent).map(\.id) == ["plain"])
    }

    @Test func aFileWithNoLanguageIsDetectedAsPlainText() {
        let menu = PreviewLanguageMenu(path: "README", choice: .detected)
        #expect(menu.detectedTitle == "Detected: Plain Text")
        #expect(menu.language == nil)
        #expect(PreviewLanguageMenu(path: "notes.txt", choice: .language("py")).language == "python", "aliases resolve")
    }

    @Test func anUnknownStoredLanguageIsPlain() {
        #expect(PreviewLanguageMenu.resolve(.language("cobol"), path: "a.swift") == nil)
    }

    @Test func pickingTheDetectedLanguageFollowsTheFileAgain() {
        #expect(PreviewLanguageMenu.choice(picking: "swift", path: "a.swift") == .detected)
        #expect(PreviewLanguageMenu.choice(picking: "python", path: "a.swift") == .language("python"))
        #expect(PreviewLanguageMenu.choice(picking: nil, path: "a.swift") == .plain)
        #expect(PreviewLanguageMenu.choice(picking: nil, path: "README") == .detected)
    }
}
