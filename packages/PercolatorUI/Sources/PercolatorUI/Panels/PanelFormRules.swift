import Foundation
import PercolatorProtocol

/// What a panel form draws (#1420, spec `docs/internals/panels.md` Form), apart from the views: labels and where a form
/// lays out. Date values: `PanelFormDates`.
public enum PanelFormRules {
    /// A list header's form is an inline add (fields and submit in one row); anywhere else, a grouped form.
    public enum Layout: Equatable, Sendable {
        case inline
        case grouped
    }

    public static func layout(inHeader: Bool) -> Layout { inHeader ? .inline : .grouped }

    /// The field a form takes the keyboard in when its panel is asked to (#1502): the first one typed in; nil: none is.
    static func firstTypedField(_ form: PanelForm) -> String? {
        for case .input(let input) in form.fields where input.disabled != true && (input.kind == .text || input.kind == .textarea) {
            return input.id
        }
        return nil
    }

    /// The visible label: a required field's gets a trailing `*`.
    public static func label(_ input: PanelInput) -> String {
        input.required == true ? "\(input.label) *" : input.label
    }

    /// What VoiceOver reads: the label, "required", then the error.
    public static func accessibilityLabel(_ input: PanelInput) -> String {
        var parts = [input.label]
        if input.required == true { parts.append(String(localized: "required", bundle: #bundle)) }
        return parts.joined(separator: ", ")
    }
}
