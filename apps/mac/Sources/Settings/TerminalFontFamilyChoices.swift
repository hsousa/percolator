import AppKit
import PercolatorClient

/// The terminal font family picker's entries (#125): "System Monospaced" (tag `""`, stored as no family) first, then
/// the installed monospaced families sorted, plus the stored value when it is not one of them: as itself when it still
/// resolves (a PostScript name such as "Courier-Bold", which the renderer applies), else as "<name> (not installed)" so
/// the setting is not silently lost.
struct TerminalFontFamilyChoices: Equatable {
    struct Choice: Equatable, Identifiable {
        /// The stored value: the family name, `""` = system monospaced.
        let id: String
        let title: String
    }

    static let systemTitle = "System Monospaced"

    let choices: [Choice]

    /// `families`: the installed monospaced family names, any order. `stored`: the family currently stored (nil/blank =
    /// system). `resolves`: whether a stored name outside `families` still names a font (default: `NSFont(name:size:)`).
    init(families: [String], stored: String?, resolves: (String) -> Bool = TerminalFontFamilyChoices.fontResolves) {
        let installed = Set(families)
        var list = [Choice(id: "", title: Self.systemTitle)]
        list += installed.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.filter { !$0.isEmpty }
            .map { Choice(id: $0, title: $0) }
        if let stored = TerminalFontSetting(storedFamily: stored, storedSize: nil).family, !installed.contains(stored) {
            list.append(Choice(id: stored, title: resolves(stored) ? stored : "\(stored) (not installed)"))
        }
        choices = list
    }

    static func fontResolves(_ name: String) -> Bool {
        NSFont(name: name, size: CGFloat(TerminalFontSetting.defaultSize)) != nil
    }

    /// The installed families a terminal can use: fixed-pitch ones, plus any whose name contains "Nerd Font" (patched
    /// families such as "FiraCode Nerd Font" lack the fixed-pitch trait). Deduped, order of `families`.
    static func installedMonospacedFamilies(
        families: [String] = NSFontManager.shared.availableFontFamilies,
        isFixedPitch: (String) -> Bool = TerminalFontFamilyChoices.hasFixedPitchMember
    ) -> [String] {
        var seen = Set<String>()
        return families.filter { family in
            (family.contains("Nerd Font") || isFixedPitch(family)) && seen.insert(family).inserted
        }
    }

    static func hasFixedPitchMember(_ family: String) -> Bool {
        (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).contains { member in
            // availableMembers rows are [PostScript name, style, weight, traits]: index 3 is the trait mask.
            guard member.count > 3, let traits = (member[3] as? NSNumber)?.uintValue else { return false }
            return NSFontTraitMask(rawValue: traits).contains(.fixedPitchFontMask)
        }
    }
}
