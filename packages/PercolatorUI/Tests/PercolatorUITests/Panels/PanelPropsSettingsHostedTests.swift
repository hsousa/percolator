#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A panel's props on its Settings page (#1486), hosted: every kind lays out, set or not, with unused values below; a page
/// without props adds nothing. Writing them is `PanelSettingsUITests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelPropsSettingsHostedTests {
    private func height(_ info: PanelInfo, _ settings: PanelSettingsValues, scope: PanelSettingsPresentation.Scope = .host) async -> CGFloat {
        let model = PanelSettingsModel(scope: scope, catalog: { [] }, approve: { _, _ in }, setSetting: { _, _, _, _ in Issue.record("wrote on its own") })
        let sections = VStack { PanelPropsSections(info: info, model: model, settings: settings, level: scope.startLevel, editable: true) { _, work in Task { try? await work() } } }
        let window = TestWindow(width: 500, height: 900)
        let hosting = NSHostingView(rootView: sections)
        window.contentView = hosting
        window.show()
        await runMainLoop(for: 0.1)
        let height = hosting.fittingSize.height
        window.close()
        await runMainLoop(for: 0.05)
        return height
    }

    @Test func everyKindLaysOutSetOrNotAndUnusedValuesFollow() async {
        var info = PanelInfo(name: "prs", source: .host, folder: "/p/prs")
        let bare = await height(info, PanelSettingsValues())
        info.propFields = [
            PanelProp(name: "drafts", defaultValue: .bool(false), kind: .toggle),
            PanelProp(name: "limit", defaultValue: .number(10), help: "How many"),
            PanelProp(name: "note", defaultValue: .string("a\nb"), kind: .textarea, label: "Note"),
            PanelProp(name: "state", defaultValue: .string("open"), kind: .picker, options: [PanelOption(value: "open", title: "Open")]),
        ]
        let defaults = await height(info, PanelSettingsValues())
        var settings = values(["limit": .number(5)])
        let set = await height(info, settings)
        settings.host?.panelProps?["prs"]?["gone"] = .string("x")
        let unused = await height(info, settings)
        #expect(bare < defaults && defaults <= set && set < unused, "\(bare) \(defaults) \(set) \(unused)")
    }

    // MARK: choices (#1569)

    /// The form over a panel whose program lists a prop's choices, its window open for `check`. The program answers `answer`
    /// once `released`, so the form is seen loading first, however late a loaded Mac lays it out (#1686).
    @MainActor private final class ChoicesForm {
        private(set) var asked = 0
        var released = false
        private var hosting: NSView?

        var height: CGFloat { hosting?.fittingSize.height ?? 0 }

        func show(needsApproval: Bool = false, settings: PanelSettingsValues, answer: PanelChoices, _ check: () async -> Void) async {
            let info = PanelInfo(name: "prs", source: .host, folder: "/p/prs", needsApproval: needsApproval, propFields: [
                PanelProp(name: "project", defaultValue: .string("")),
                PanelProp(name: "view", defaultValue: .string(""), choices: PanelPropChoices(dependsOn: ["project"])),
            ])
            let model = PanelSettingsModel(
                scope: .host, catalog: { [] }, approve: { _, _ in }, setSetting: { _, _, _, _ in Issue.record("wrote on its own") },
                choices: { panel, prop, values, _ in
                    #expect(panel == "prs" && prop == "view" && values == ["project": .string("P"), "view": .string("kept")])
                    self.asked += 1
                    _ = await waitFor { self.released }
                    return answer
                })
            let window = TestWindow(width: 500, height: 900)
            let hosting = NSHostingView(rootView: VStack {
                PanelPropsSections(info: info, model: model, settings: settings, level: .host, editable: true) { _, _ in }
            })
            self.hosting = hosting
            window.contentView = hosting
            window.show()
            await check()
            released = true
            window.close()
            await runMainLoop(for: 0.05)
        }
    }

    private static let listed = PanelChoices(options: [PanelOption(value: "v", title: "View", symbol: "tray")])
    private static let failure = PanelRunError(message: "The panel exited with status 4", stderr: "a\nb", exitCode: 4, at: Date(timeIntervalSince1970: 0))

    @Test func aShownFormAsksForTheChoicesOnceAndShowsTheAnswer() async {
        let settings = values(["project": .string("P"), "view": .string("kept")])
        // Not approved: nothing is asked, and the prop is a plain field.
        let plain = ChoicesForm()
        var plainHeight: CGFloat = 0
        await plain.show(needsApproval: true, settings: settings, answer: Self.listed) {
            #expect(await staysFalse(for: .milliseconds(200)) { plain.asked > 0 })
            plainHeight = plain.height
        }
        // The line saying that the choices load goes once they are listed, and gives way to a longer one saying why they aren't.
        let answers: [(PanelChoices, (_ height: CGFloat, _ loading: CGFloat) -> Bool)] = [
            (Self.listed, { $0 < $1 }), (PanelChoices(error: Self.failure), { $0 > $1 }),
        ]
        for (answer, isShown) in answers {
            let form = ChoicesForm()
            await form.show(settings: settings, answer: answer) {
                #expect(await waitFor { form.height > plainHeight }, "nothing says that the choices load")
                let loading = form.height
                form.released = true
                #expect(await waitFor { isShown(form.height, loading) }, "\(form.height) after \(loading)")
                #expect(form.asked == 1)
            }
        }
    }

    @Test func aFailureAndAnEmptyListAddALineUnderTheMenu() {
        let info = PanelInfo(name: "prs", source: .host, folder: "/p/prs", propFields: [PanelProp(name: "view", defaultValue: .string(""))])
        let row = PanelSettingsPresentation.propRows(info, scope: .host, settings: values(["view": .string("kept")]))[0]
        func height(_ choices: PanelPropChoicesModel.State) -> CGFloat {
            NSHostingView(rootView: PanelPropEditor(row: row, editable: true, choices: choices) { _, _ in }.frame(width: 500)).fittingSize.height
        }
        let listed = height(.loaded(Self.listed.options ?? []))
        let (none, failed) = (height(.loaded([])), height(.failed(.run(Self.failure))))
        #expect(listed < none, "nothing says that there are no choices: \(listed) \(none)")
        #expect(none < failed, "\(none) \(failed)")
    }

    @Test func aValueThatIsntListedStaysInTheMenuAsItIs() {
        let options = [PanelOption(value: "v1", title: "Backlog"), PanelOption(value: "v2", title: "Done")]
        #expect(PanelPropChoicesText.items(options, current: "v2") == options)
        #expect(PanelPropChoicesText.items(options, current: "gone") == [PanelOption(value: "gone", title: "gone")] + options)
        #expect(PanelPropChoicesText.items(options, current: "").first == PanelOption(value: "", title: "Not set"))
        #expect(PanelPropChoicesText.items(options + [PanelOption(value: "", title: "None")], current: "").count == 3)
        #expect(PanelPropChoicesText.title(of: "v1", in: options) == "Backlog" && PanelPropChoicesText.title(of: "x", in: options) == "x")
    }

    @Test func aFailureSaysWhatTheProgramSaid() {
        let at = Date(timeIntervalSince1970: 0)
        #expect(PanelPropChoicesText.problem(.run(PanelRunError(message: "It failed", stderr: "sign in\n", at: at))) == "Couldn't load the choices. It failed: sign in")
        #expect(PanelPropChoicesText.problem(.run(PanelRunError(message: "It failed", at: at))) == "Couldn't load the choices. It failed")
        #expect(PanelPropChoicesText.problem(.needsApproval).contains("Approve"))
        #expect(PanelPropChoicesText.problem(.request(ProtocolError(code: .internalError, message: "x"))).hasPrefix("Couldn't load the choices. "))
    }

    /// ADR 0058: a value the project's file holds unapproved is told under its prop.
    @Test func aValueWaitingForTrustAddsItsLine() async {
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p1")
        let info = PanelInfo(name: "prs", source: .project, folder: "/p/prs", propFields: [PanelProp(name: "limit", defaultValue: .number(10))])
        func height(applied: Bool) async -> CGFloat {
            let layers = PanelSettingLayers(shared: PanelSettings(props: ["limit": .number(5)]), sharedApplied: applied)
            return await self.height(info, PanelSettingsValues(projects: [project: ["prs": layers]]), scope: .project(project))
        }
        let (applied, waiting) = (await height(applied: true), await height(applied: false))
        #expect(applied < waiting, "\(applied) \(waiting)")
    }

    /// #1568: a level that is no longer offered falls back to the page's first.
    @Test func theFormKeepsTheChosenLevelOnlyWhileItIsOffered() {
        let scope = PanelSettingsPresentation.Scope.project(ProjectID(host: HostID(rawValue: "h"), local: "p1"))
        #expect(PanelSettingsForm.level(nil, of: [.user, .shared], scope: scope) == .user)
        #expect(PanelSettingsForm.level(.shared, of: [.user, .shared], scope: scope) == .shared)
        #expect(PanelSettingsForm.level(.shared, of: [.user], scope: scope) == .user)
        #expect(PanelSettingsForm.level(nil, of: [.host], scope: .host) == .host)
    }

    private func values(_ props: [String: JSONValue]) -> PanelSettingsValues {
        var host = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        host.panelProps = ["prs": props]
        return PanelSettingsValues(host: host)
    }

    private func row(_ value: JSONValue, default fallback: JSONValue = .number(10)) -> PanelSettingsPresentation.PropRow {
        let info = PanelInfo(name: "prs", source: .host, folder: "/p/prs", propFields: [PanelProp(name: "x", defaultValue: fallback)])
        return PanelSettingsPresentation.propRows(info, scope: .host, settings: values(["x": value]))[0]
    }

    @Test func typedTextIsSentOnceAndTextOfTheWrongKindStaysWithWhy() {
        let row = row(.number(5))
        var draft = PanelPropDraft(row)
        #expect(draft.draft.text == "5" && draft.commit(row) == nil)
        draft.draft.text = "many"
        #expect(draft.commit(row) == nil && draft.problem == "Enter a number." && draft.draft.text == "many")
        draft.draft.text = "7"
        #expect(draft.commit(row)?.value == .number(7) && draft.problem == nil)
        #expect(draft.commit(row) == nil, "leaving the field after Return sends nothing more")
        // `null` typed for a null default unsets it.
        let any = self.row(.string("a"), default: .null)
        var null = PanelPropDraft(any)
        null.draft.text = "null"
        let sent = null.commit(any)
        #expect(sent != nil && sent?.value == nil)
    }

    @Test func aRefusedTextCanBeSentAgainAndARefusedResetShowsTheKeptValue() throws {
        let row = row(.number(5))
        var draft = PanelPropDraft(row)
        draft.draft.text = "7"
        let committed = draft.commit(row)
        let sent = try #require(committed)
        draft.refused(sent)
        #expect(draft.draft.text == "7" && draft.commit(row)?.value == .number(7))

        var reset = PanelPropDraft(row)
        reset.draft.text = "many"
        let back = reset.reset(row)
        #expect(back.value == nil && reset.draft.text == "10" && reset.commit(row) == nil, "a reset drops what was typed")
        reset.refused(back)
        #expect(reset.draft.text == "5" && !reset.draft.isDirty)
        // Text typed while the write was on its way stays.
        let late = reset.reset(row)
        reset.draft.text = "8"
        reset.refused(late)
        #expect(reset.draft.text == "8")
    }

    /// #1516: in a project a reset shows the host's value, and the footers say who a change is for.
    @Test func aProjectsResetShowsTheHostsValueAndFootersSayWhoItIsFor() {
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p1")
        let info = PanelInfo(name: "prs", source: .host, folder: "/p/prs", propFields: [PanelProp(name: "x", defaultValue: .number(10))])
        var settings = values(["x": .number(5)])
        settings.projects[project] = ["prs": PanelSettingLayers(user: PanelSettings(props: ["x": .number(1)]))]
        let row = PanelSettingsPresentation.propRows(info, scope: .hostPanel(in: project), settings: settings)[0]
        var draft = PanelPropDraft(row)
        let sent = draft.reset(row)
        #expect(sent.value == nil && sent.kept == "1" && draft.draft.text == "5")

        // `null` typed over the host's value goes back to it, and says so.
        var any = row
        any.prop.defaultValue = .null
        any.value = .string("a/b")
        any.inherited = .string("a/b")
        var null = PanelPropDraft(any)
        null.draft.text = "null"
        let unset = null.commit(any)
        #expect(unset != nil && unset?.value == nil && null.draft.text == "a/b" && null.commit(any) == nil)

        let panel = PanelSettingsPresentation.Scope.hostPanel(in: project)
        #expect(PanelSettingsText.audience(.user, scope: panel).contains("Saved in .percolator.local.json."))
        #expect(PanelSettingsText.audience(.shared, scope: panel).contains("Saved in .percolator.json."))
        #expect(!PanelSettingsText.audience(.user, scope: panel, hasProjectFiles: false).contains(".percolator"), "a project without git has no file")
        #expect(PanelSettingsText.audience(.host, scope: .host) != PanelSettingsText.audience(.host, scope: panel))
        #expect(PanelSettingsText.waiting("3").contains("\u{201C}3\u{201D}"))
        let notes = [PanelSettingsPresentation.Winner.tab, .level(.user), .level(.shared)].map { PanelSettingsText.overridden(by: $0, "3") }
        #expect(Set(notes).count == 3 && notes.allSatisfy { $0.contains("\u{201C}3\u{201D}") })
    }

    @Test func aValueFromTheHostReplacesOnlyUntouchedText() {
        let row = row(.number(5))
        var draft = PanelPropDraft(row)
        draft.follow(.number(6), isEditing: true)
        #expect(draft.draft.text == "6")
        draft.draft.text = "many"
        _ = draft.commit(row)
        draft.follow(.number(7), isEditing: true)
        #expect(draft.draft.text == "many" && draft.problem != nil)
        draft.follow(.number(8), isEditing: false)
        #expect(draft.draft.text == "8" && draft.problem == nil)
    }

    @Test func aProblemSaysWhatTheValueIs() {
        let defaults: [JSONValue] = [.number(1), .bool(true), .array([]), .object([:]), .string("x")]
        let texts = defaults.map { PanelPropText.problem(PanelProp(name: "x", defaultValue: $0)) }
        #expect(texts == ["Enter a number.", "Enter true or false.", "Enter a JSON list.", "Enter a JSON object.", "This isn't a value it takes."])
    }
}
#endif
