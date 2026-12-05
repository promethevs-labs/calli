import SwiftUI

/// The Settings window (app menu, Settings, or Command-comma): every setting,
/// grouped under vertical tabs. It shares saved values with the main window
/// through UserDefaults, so changes apply there at once.
struct SettingsPageView: View {
    @ObservedObject var ai: AIController

    @AppStorage(SettingsKey.settingsTab) private var storedTab: String = SettingsTab.fallback.rawValue
    @AppStorage(SettingsKey.theme) private var storedTheme: String = AppTheme.fallback.rawValue
    @AppStorage(SettingsKey.navStyle) private var storedNavStyle: String = NavStyle.fallback.rawValue
    @AppStorage(SettingsKey.font) private var storedFont: String = ""
    @AppStorage(SettingsKey.fontSize) private var storedFontSize: Double = Double(FontCatalog.defaultSize)
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let installedBureau = FontCatalog.installedBureau()

    private var tab: SettingsTab { SettingsTab(storedValue: storedTab) }
    private var theme: AppTheme { AppTheme(storedValue: storedTheme) }
    private var palette: ThemePalette {
        theme.resolved(systemIsDark: systemColorScheme == .dark).palette
    }
    private var primary: Color { palette.text.color }
    private var secondary: Color { palette.text.color.opacity(0.62) }

    private var selectedFont: String {
        FontCatalog.resolvedFontName(stored: storedFont, bureau: installedBureau, isAvailable: FontCatalog.isFontAvailable)
    }

    var body: some View {
        HStack(spacing: 0) {
            tabs
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .appearance: appearance
                    case .ai: aiSection
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .id(tab)
                .transition(.opacity)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 660, height: 420)
        .background(palette.background.color)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: tab)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: palette)
        .onChange(of: storedTheme) { _, _ in
            theme.applyToApp()
        }
    }

    private var tabs: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.allCases) { option in
                SettingsTabButton(tab: option, isSelected: option == tab, palette: palette) {
                    storedTab = option.rawValue
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 170)
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Appearance")

            SettingsRow(label: "Theme", color: secondary, labelWidth: 96) {
                ThemePicker(palette: palette, theme: Binding(
                    get: { theme },
                    set: { storedTheme = $0.rawValue }
                ))
            }
            Divider()
            SettingsRow(label: "Bar", color: secondary, labelWidth: 96) {
                VStack(alignment: .leading, spacing: 5) {
                    NavStylePicker(palette: palette, navStyle: Binding(
                        get: { NavStyle(storedValue: storedNavStyle) },
                        set: { storedNavStyle = $0.rawValue }
                    ))
                    note("How the bottom bar shows its items.")
                }
            }
            Divider()
            SettingsRow(label: "Font", color: secondary, labelWidth: 96) {
                FontPicker(
                    palette: palette,
                    choices: FontCatalog.choices(bureau: installedBureau),
                    selectedFont: selectedFont,
                    randomFontName: "",
                    onSelect: { storedFont = $0.fontName },
                    onRandom: {
                        if let random = FontCatalog.randomFont() {
                            storedFont = random.fontName
                        }
                    }
                )
                .frame(maxWidth: 300)
            }
            Divider()
            SettingsRow(label: "Size", color: secondary, labelWidth: 96) {
                SizePicker(palette: palette, fontSize: Binding(
                    get: {
                        let size = CGFloat(storedFontSize)
                        return FontCatalog.sizes.contains(size) ? size : FontCatalog.defaultSize
                    },
                    set: { storedFontSize = Double($0) }
                ))
            }
        }
    }

    private var aiSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("AI")
            note("Add a key to chat about an entry inside Calli. Without one, Chat still opens ChatGPT or Claude in your browser.")
                .padding(.bottom, 8)
            AISettingsSection(controller: ai, palette: palette, labelWidth: 96)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(primary)
            .padding(.bottom, 8)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 8)
    }
}

private struct SettingsTabButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let palette: ThemePalette
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let primary = palette.text.color
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: tab.icon)
                    .font(.system(size: 12))
                    .frame(width: 16)
                Text(tab.label)
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .foregroundColor(isSelected || isHovering ? primary : primary.opacity(0.62))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? palette.chipSelected.color : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isSelected)
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}
