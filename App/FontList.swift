import AppKit
import WaveScene

/// A font family installed on the Mac, with the PostScript name of its plainest face, which is what is kept.
struct InstalledFont: Identifiable {
    let family, name: String
    var id: String { name }

    /// Every family but those that come with the app, which are listed by themselves.
    @MainActor static let all: [InstalledFont] = {
        SceneFonts.register()
        let manager = NSFontManager.shared
        let bundled = Set(SceneFonts.bundled.map(SceneFonts.displayName))
        return manager.availableFontFamilies.compactMap { family in
            guard !bundled.contains(family), !family.hasPrefix(".") else { return nil }
            let faces = (manager.availableMembers(ofFontFamily: family) ?? []).compactMap { member -> (String, Int)? in
                // Each is a PostScript name, a style name, a weight where 5 is regular, and traits.
                guard member.count >= 4, let name = member[0] as? String, let weight = member[2] as? Int,
                      let traits = member[3] as? UInt
                else { return nil }
                let unusual: NSFontTraitMask = [.italicFontMask, .condensedFontMask, .expandedFontMask]
                let isUnusual = !NSFontTraitMask(rawValue: traits).isDisjoint(with: unusual)
                return (name, abs(weight - 5) + (isUnusual ? 100 : 0))
            }
            return faces.min { $0.1 < $1.1 }.map { InstalledFont(family: family, name: $0.0) }
        }
    }()
}
