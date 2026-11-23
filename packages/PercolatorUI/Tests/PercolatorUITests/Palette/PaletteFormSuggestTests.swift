import PercolatorClient
import Testing
@testable import PercolatorUI

@MainActor final class SuggestAsked {
    var values: [[String: String]] = []
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteFormSuggestTests {
    let clock = ManualClock()
    let asked = SuggestAsked()

    private func model(shownWhen: Bool = false) -> PaletteModel {
        let asked = asked
        let form = PaletteForm(
            fields: [
                PaletteFormField(
                    id: "mode", label: "Mode", initial: "a", kind: .choice([.init(id: "a", title: "A"), .init(id: "b", title: "B")])),
                PaletteFormField(id: "name", label: "Name", initial: "x"),
                PaletteFormField(id: "extra", label: "Extra", shownWhen: .init(id: "mode", equals: "b")),
            ], submitTitle: "Go",
            suggest: { values in
                asked.values.append(values)
                return ["extra": "for-\(values["name"] ?? "")"]
            },
            submit: { _ in nil })
        return PaletteModel(
            plugins: [], context: PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")]),
            clock: clock, debounce: .milliseconds(150), page: PalettePage(id: "p", title: "P", content: .form(form)))
    }

    @Test func aPlaceholderArrivesOnlyAfterTheValuesSettle() async {
        let model = model()
        await clock.waitForSleepers(1)
        model.formValues["name"] = "xy"
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { model.formPlaceholders == ["extra": "for-xy"] })
        #expect(asked.values.map { $0["name"] } == ["xy"], "the first edit's ask was cancelled before it ran")
    }

    @Test func anEditClearsTheShownPlaceholderAtOnce() async {
        let model = model()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { model.formPlaceholders == ["extra": "for-x"] })
        model.formValues["name"] = "z"
        #expect(model.formPlaceholders.isEmpty, "never the previous values' answer")
        #expect(model.formInput.placeholders.isEmpty)
    }

    @Test func backingOutCancelsThePendingAsk() async {
        let model = model()
        await clock.waitForSleepers(1)
        model.close()
        clock.advance(by: .milliseconds(150))
        #expect(await staysFalse(for: TestTiming.prompt) { !self.asked.values.isEmpty })
        #expect(model.formPlaceholders.isEmpty)
    }

    @Test func aConditionalFieldFollowsAnotherAndFocusSkipsChoicesAndHiddenFields() {
        let model = model()
        #expect(model.visibleFormFields.map(\.id) == ["mode", "name"])
        #expect(model.formFocus == "name")
        #expect(model.handle(.tab))
        #expect(model.formFocus == "name", "the only focusable visible field")
        model.formValues["mode"] = "b"
        #expect(model.visibleFormFields.map(\.id) == ["mode", "name", "extra"])
        #expect(model.handle(.tab))
        #expect(model.formFocus == "extra")
    }
}
