import AppKit
import SwiftUI

/// Keys for the preferences the settings menu saves in UserDefaults.
enum SettingsKey {
    /// Kept from upstream Freewrite, where it held "light" or "dark".
    static let theme = "colorScheme"
    static let font = "selectedFont"
    static let fontSize = "fontSize"
    static let navStyle = "navStyle"
    /// The Settings page tab shown last.
    static let settingsTab = "settingsTab"
}

/// Sections of the Settings page.
enum SettingsTab: String, CaseIterable, Identifiable {
    case appearance
    case ai

    static let fallback: SettingsTab = .appearance

    var id: String { rawValue }

    var label: String {
        switch self {
        case .appearance: return "Appearance"
        case .ai: return "AI"
        }
    }

    var icon: String {
        switch self {
        case .appearance: return "textformat"
        case .ai: return "bubble.left"
        }
    }

    init(storedValue: String?) {
        self = storedValue.flatMap(SettingsTab.init(rawValue:)) ?? SettingsTab.fallback
    }
}

/// The theme a person picks in the settings menu.
enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark
    case cream

    static let fallback: AppTheme = .light

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        case .cream: return "Cream"
        }
    }

    /// Reads a stored value. Unknown or missing values fall back to light,
    /// which is what upstream Freewrite started with.
    init(storedValue: String?) {
        self = storedValue.flatMap(AppTheme.init(rawValue:)) ?? AppTheme.fallback
    }

    /// The window appearance this theme needs. `nil` follows macOS.
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light, .cream: return .aqua
        case .dark: return .darkAqua
        }
    }

    /// The palette to draw with, given whether macOS is currently dark.
    func resolved(systemIsDark: Bool) -> ResolvedTheme {
        switch self {
        case .system: return systemIsDark ? .dark : .light
        case .light: return .light
        case .dark: return .dark
        case .cream: return .cream
        }
    }

    /// Applies the theme to every window, popover and menu of the app.
    @MainActor
    func applyToApp() {
        NSApplication.shared.appearance = appearanceName.flatMap(NSAppearance.init(named:))
    }
}

/// A theme after "System" has been turned into light or dark.
enum ResolvedTheme: String, CaseIterable {
    case light
    case dark
    case cream

    var isDark: Bool { self == .dark }

    var palette: ThemePalette {
        switch self {
        case .light:
            return ThemePalette(
                background: RGB(1, 1, 1),
                text: RGB(0.20, 0.20, 0.20),
                popoverBackground: RGB(1, 1, 1),
                menuBackground: RGB(1, 1, 1),
                chipSelected: RGB(0.92, 0.92, 0.92)
            )
        case .dark:
            return ThemePalette(
                background: RGB(0, 0, 0),
                text: RGB(0.9, 0.9, 0.9),
                popoverBackground: RGB(0.333, 0.333, 0.333),
                menuBackground: RGB(0.11, 0.11, 0.11),
                chipSelected: RGB(0.24, 0.24, 0.24)
            )
        case .cream:
            return ThemePalette(
                background: RGB(hex: 0xF6F1E5),
                text: RGB(hex: 0x3A352D),
                popoverBackground: RGB(hex: 0xFBF8F0),
                menuBackground: RGB(hex: 0xFBF8F0),
                chipSelected: RGB(hex: 0xEAE2D0)
            )
        }
    }
}

/// A plain sRGB colour, kept separate from SwiftUI so tests can read it.
struct RGB: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hex: UInt32) {
        self.init(
            Double((hex >> 16) & 0xFF) / 255,
            Double((hex >> 8) & 0xFF) / 255,
            Double(hex & 0xFF) / 255
        )
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    /// WCAG relative luminance, used to check text contrast in tests.
    var luminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    func contrastRatio(against other: RGB) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

struct ThemePalette: Equatable {
    /// Page, bottom bar and sidebar background.
    let background: RGB
    /// Entry text.
    let text: RGB
    /// Chat and camera-permission popovers.
    let popoverBackground: RGB
    /// The settings menu panel.
    let menuBackground: RGB
    /// Background of the selected option in the settings menu.
    let chipSelected: RGB
}

/// How bottom bar items are drawn.
enum NavStyle: String, CaseIterable, Identifiable {
    case icon
    case text
    case both

    static let fallback: NavStyle = .text

    var id: String { rawValue }

    var label: String {
        switch self {
        case .icon: return "Icons"
        case .text: return "Text"
        case .both: return "Both"
        }
    }

    init(storedValue: String?) {
        self = storedValue.flatMap(NavStyle.init(rawValue:)) ?? NavStyle.fallback
    }

    var showsIcon: Bool { self != .text }
    var showsTitle: Bool { self != .icon }

    /// Menus keep their labels: an icon-only list of choices is hard to read.
    /// So a menu shows icons beside labels whenever the bar shows icons.
    var menuStyle: NavStyle { self == .text ? .text : .both }
}

/// A font the settings menu offers by name.
struct FontChoice: Identifiable, Equatable {
    let label: String
    /// The name handed to `Font.custom` and `NSFont(name:)`.
    let fontName: String

    var id: String { fontName }
}

enum FontCatalog {
    static let sourceSerif = FontChoice(label: "Source Serif", fontName: "SourceSerif4-Regular")
    static let lato = FontChoice(label: "Lato", fontName: "Lato-Regular")
    static let arial = FontChoice(label: "Arial", fontName: "Arial")
    static let system = FontChoice(label: "System", fontName: ".AppleSystemUIFont")
    static let times = FontChoice(label: "Times", fontName: "Times New Roman")

    static let sizes: [CGFloat] = [16, 18, 20, 22, 24, 26]
    static let defaultSize: CGFloat = 18

    /// Font files shipped inside the app bundle, registered at launch. The bold
    /// faces are there so bold text and headings in chat replies have a real
    /// bold to use; they are not offered as writing fonts.
    static let bundledFontFiles = ["Lato-Regular", "Lato-Bold", "SourceSerif4-Regular", "SourceSerif4-Bold"]

    /// STK Bureau Serif is a paid font, so the app never ships it. A copy the
    /// person installed on their Mac shows up here under this label.
    static let bureauLabel = "Bureau"

    /// Finds the installed family that is STK Bureau Serif, if any.
    static func bureauFamily(in families: [String]) -> String? {
        families.first { $0.range(of: "bureau serif", options: .caseInsensitive) != nil }
    }

    /// Picks the upright member closest to regular weight from the rows that
    /// `NSFontManager.availableMembers(ofFontFamily:)` returns.
    static func regularMemberName(in members: [[Any]]) -> String? {
        let italicMask = Int(NSFontTraitMask.italicFontMask.rawValue)
        let upright = members.compactMap { member -> (name: String, weight: Int)? in
            guard member.count >= 4,
                  let name = member[0] as? String,
                  let weight = member[2] as? Int,
                  let traits = member[3] as? Int,
                  traits & italicMask == 0 else {
                return nil
            }
            return (name, weight)
        }
        // NSFontManager weights run 0 to 15, with 5 as regular.
        return upright.min { abs($0.weight - 5) < abs($1.weight - 5) }?.name
    }

    static func installedBureau() -> FontChoice? {
        let manager = NSFontManager.shared
        guard let family = bureauFamily(in: manager.availableFontFamilies) else {
            return nil
        }
        let members = manager.availableMembers(ofFontFamily: family) ?? []
        return FontChoice(label: bureauLabel, fontName: regularMemberName(in: members) ?? family)
    }

    /// The named fonts in menu order. Bureau leads when it is installed.
    static func choices(bureau: FontChoice?) -> [FontChoice] {
        [bureau, sourceSerif, lato, arial, system, times].compactMap { $0 }
    }

    /// The font used until the person picks one.
    static func defaultFontName(bureau: FontChoice?) -> String {
        (bureau ?? sourceSerif).fontName
    }

    /// Keeps a saved font only while it can still be drawn, so removing a
    /// font from the Mac does not leave the editor on a missing face.
    static func resolvedFontName(stored: String, bureau: FontChoice?, isAvailable: (String) -> Bool) -> String {
        if !stored.isEmpty && isAvailable(stored) {
            return stored
        }
        return defaultFontName(bureau: bureau)
    }

    static func isFontAvailable(_ name: String) -> Bool {
        name == system.fontName || NSFont(name: name, size: 12) != nil
    }

    /// The family a font belongs to, for showing which Random font is in use.
    static func familyName(ofFontNamed name: String) -> String? {
        NSFont(name: name, size: 12)?.familyName
    }

    /// Picks a random installed family and its upright regular member.
    static func randomFont(
        families: [String] = NSFontManager.shared.availableFontFamilies,
        members: (String) -> [[Any]] = { NSFontManager.shared.availableMembers(ofFontFamily: $0) ?? [] }
    ) -> (family: String, fontName: String)? {
        guard let family = families.randomElement() else { return nil }
        return (family, regularMemberName(in: members(family)) ?? family)
    }

    static func registerBundledFonts(in bundle: Bundle = .main) {
        for file in bundledFontFiles {
            if let url = bundle.url(forResource: file, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
}
