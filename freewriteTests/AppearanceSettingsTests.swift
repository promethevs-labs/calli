import AppKit
import Foundation
import Testing

struct AppearanceSettingsTests {
    @Test func storedThemeKeepsUpstreamValuesAndFallsBackToLight() {
        #expect(AppTheme(storedValue: "light") == .light)
        #expect(AppTheme(storedValue: "dark") == .dark)
        #expect(AppTheme(storedValue: "cream") == .cream)
        #expect(AppTheme(storedValue: "system") == .system)
        #expect(AppTheme(storedValue: nil) == .light)
        #expect(AppTheme(storedValue: "sepia") == .light)
    }

    @Test func onlySystemFollowsTheMac() {
        #expect(AppTheme.system.resolved(systemIsDark: true) == .dark)
        #expect(AppTheme.system.resolved(systemIsDark: false) == .light)
        for theme in [AppTheme.light, .dark, .cream] {
            #expect(theme.resolved(systemIsDark: true) == theme.resolved(systemIsDark: false))
        }
        #expect(AppTheme.cream.resolved(systemIsDark: true) == .cream)
    }

    @Test func themesAskForTheMatchingWindowAppearance() {
        #expect(AppTheme.system.appearanceName == nil)
        #expect(AppTheme.light.appearanceName == .aqua)
        #expect(AppTheme.cream.appearanceName == .aqua)
        #expect(AppTheme.dark.appearanceName == .darkAqua)
    }

    @Test func creamUsesTheAgreedColours() {
        let palette = ResolvedTheme.cream.palette
        #expect(palette.background == RGB(hex: 0xF6F1E5))
        #expect(palette.text == RGB(hex: 0x3A352D))
    }

    @Test func entryTextIsReadableInEveryTheme() {
        for theme in ResolvedTheme.allCases {
            let palette = theme.palette
            // WCAG AAA for body text is 7:1.
            #expect(palette.text.contrastRatio(against: palette.background) >= 7)
            #expect(palette.text.contrastRatio(against: palette.menuBackground) >= 7)
            #expect(palette.text.contrastRatio(against: palette.chipSelected) >= 4.5)
        }
    }

    @Test func navStyleDecidesWhatEachBarItemShows() {
        #expect(NavStyle(storedValue: nil) == .text)
        #expect(NavStyle(storedValue: "nonsense") == .text)
        #expect(NavStyle(storedValue: "icon") == .icon)
        #expect(NavStyle.icon.showsIcon && !NavStyle.icon.showsTitle)
        #expect(!NavStyle.text.showsIcon && NavStyle.text.showsTitle)
        #expect(NavStyle.both.showsIcon && NavStyle.both.showsTitle)
        // Menus never drop their labels.
        #expect(NavStyle.icon.menuStyle == .both)
        #expect(NavStyle.both.menuStyle == .both)
        #expect(NavStyle.text.menuStyle == .text)
    }

    @Test func bureauIsOfferedOnlyWhenInstalled() {
        #expect(FontCatalog.bureauFamily(in: ["Arial", "Times New Roman"]) == nil)
        #expect(FontCatalog.bureauFamily(in: ["Arial", "STK Bureau Serif"]) == "STK Bureau Serif")
        // The sans sibling is a different font and must not match.
        #expect(FontCatalog.bureauFamily(in: ["STK Bureau Sans"]) == nil)

        let withoutBureau = FontCatalog.choices(bureau: nil)
        #expect(withoutBureau.first == FontCatalog.sourceSerif)
        #expect(!withoutBureau.contains { $0.label == FontCatalog.bureauLabel })

        let bureau = FontChoice(label: FontCatalog.bureauLabel, fontName: "STKBureauSerif-Book")
        #expect(FontCatalog.choices(bureau: bureau).first == bureau)
        #expect(FontCatalog.defaultFontName(bureau: bureau) == "STKBureauSerif-Book")
        #expect(FontCatalog.defaultFontName(bureau: nil) == "SourceSerif4-Regular")
    }

    @Test func regularMemberSkipsItalicsAndPicksTheNearestWeight() {
        let italic = Int(NSFontTraitMask.italicFontMask.rawValue)
        let members: [[Any]] = [
            ["Face-BookItalic", "Book Italic", 5, italic],
            ["Face-Bold", "Bold", 9, 0],
            ["Face-Book", "Book", 4, 0],
            ["Face-Light", "Light", 3, 0],
        ]
        #expect(FontCatalog.regularMemberName(in: members) == "Face-Book")
        #expect(FontCatalog.regularMemberName(in: []) == nil)
        #expect(FontCatalog.regularMemberName(in: [["Face-Italic", "Italic", 5, italic]]) == nil)
    }

    @Test func savedFontIsKeptOnlyWhileItCanBeDrawn() {
        let available: (String) -> Bool = { $0 == "Lato-Regular" }
        #expect(FontCatalog.resolvedFontName(stored: "Lato-Regular", bureau: nil, isAvailable: available) == "Lato-Regular")
        #expect(FontCatalog.resolvedFontName(stored: "Gone-Regular", bureau: nil, isAvailable: available) == "SourceSerif4-Regular")
        #expect(FontCatalog.resolvedFontName(stored: "", bureau: nil, isAvailable: available) == "SourceSerif4-Regular")
    }

    @Test func settingsTabFallsBackToAppearance() {
        #expect(SettingsTab(storedValue: "ai") == .ai)
        #expect(SettingsTab(storedValue: nil) == .appearance)
        #expect(SettingsTab(storedValue: "billing") == .appearance)
    }

    @Test func randomFontUsesTheFamilysRegularMember() {
        let members: [[Any]] = [["Solo-Bold", "Bold", 9, 0], ["Solo-Regular", "Regular", 5, 0]]
        let pick = FontCatalog.randomFont(families: ["Solo"], members: { _ in members })
        #expect(pick?.family == "Solo")
        #expect(pick?.fontName == "Solo-Regular")
        // A family with no usable member falls back to its own name.
        #expect(FontCatalog.randomFont(families: ["Odd"], members: { _ in [] })?.fontName == "Odd")
        #expect(FontCatalog.randomFont(families: [], members: { _ in [] }) == nil)
    }

    @Test func bundledSourceSerifFileIsNamedAsTheCatalogExpects() throws {
        // The test bundle has no host app, so read the font from the source tree.
        let fontURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("freewrite/fonts/SourceSerif4-Regular.ttf")
        let descriptors = try #require(CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor])
        let names = descriptors.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
        #expect(names == [FontCatalog.sourceSerif.fontName])
        #expect(FontCatalog.bundledFontFiles.contains("SourceSerif4-Regular"))
        // Every file the app registers at launch is in the fonts folder.
        for file in FontCatalog.bundledFontFiles {
            let url = fontURL.deletingLastPathComponent().appendingPathComponent(file + ".ttf")
            #expect(FileManager.default.fileExists(atPath: url.path), "missing \(file).ttf")
        }
    }
}
