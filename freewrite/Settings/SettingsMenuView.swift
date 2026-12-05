import SwiftUI

/// The icon, the title, or both, for one bottom bar item.
struct NavItemLabel: View {
    let icon: String
    let title: String
    let style: NavStyle
    var size: CGFloat = 13

    var body: some View {
        HStack(spacing: 5) {
            if style.showsIcon {
                Image(systemName: icon)
            }
            if style.showsTitle {
                Text(title)
            }
        }
        .font(.system(size: size))
    }
}

/// A bottom bar button that follows the chosen bar style and keeps its own
/// hover state. Icon-only buttons get a tooltip with their title.
struct NavBarButton: View {
    let icon: String
    let title: String
    let style: NavStyle
    let color: Color
    let hoverColor: Color
    var onHoverChange: (Bool) -> Void = { _ in }
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            NavItemLabel(icon: icon, title: title, style: style)
                .foregroundColor(isHovering ? hoverColor : color)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(style.showsTitle ? "" : title)
        .accessibilityLabel(title)
        .onHover { hovering in
            isHovering = hovering
            onHoverChange(hovering)
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

/// Quick settings: the panel that opens above the bottom bar's Settings
/// button. It holds what a writer changes mid-session. Everything else,
/// including API keys, lives on the Settings page (`SettingsPageView`).
struct SettingsMenuView: View {
    let palette: ThemePalette
    let fontChoices: [FontChoice]
    let selectedFont: String
    /// Family name of the font the Random option last picked, if any.
    let randomFontName: String
    let showsBackspace: Bool
    let isFullscreen: Bool

    @Binding var fontSize: CGFloat
    @Binding var theme: AppTheme
    @Binding var backspaceDisabled: Bool

    let onSelectFont: (FontChoice) -> Void
    let onRandomFont: () -> Void
    let onToggleFullscreen: () -> Void
    let onOpenSettingsPage: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var secondaryColor: Color { palette.text.color.opacity(0.62) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(label: "Font", color: secondaryColor) {
                FontPicker(
                    palette: palette,
                    choices: fontChoices,
                    selectedFont: selectedFont,
                    randomFontName: randomFontName,
                    onSelect: onSelectFont,
                    onRandom: onRandomFont
                )
            }

            Divider()

            SettingsRow(label: "Size", color: secondaryColor) {
                SizePicker(palette: palette, fontSize: $fontSize)
            }

            Divider()

            SettingsRow(label: "Theme", color: secondaryColor) {
                ThemePicker(palette: palette, theme: $theme)
            }

            if showsBackspace {
                Divider()

                SettingsRow(label: "Backspace", color: secondaryColor) {
                    HStack(spacing: 4) {
                        SettingsChip(title: "On", isSelected: !backspaceDisabled, palette: palette) {
                            backspaceDisabled = false
                        }
                        SettingsChip(title: "Off", isSelected: backspaceDisabled, palette: palette) {
                            backspaceDisabled = true
                        }
                    }
                }
            }

            Divider()

            SettingsRow(label: "Fullscreen", color: secondaryColor) {
                SettingsChip(title: isFullscreen ? "Exit fullscreen" : "Enter fullscreen", isSelected: false, palette: palette) {
                    onToggleFullscreen()
                }
            }

            Divider()

            SettingsRow(label: "More", color: secondaryColor) {
                SettingsChip(title: "All settings", isSelected: false, palette: palette) {
                    onOpenSettingsPage()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(width: 380)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(palette.menuBackground.color)
                .shadow(color: Color.black.opacity(0.14), radius: 14, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.gray.opacity(0.28), lineWidth: 0.5)
        )
        // Swallow clicks on the panel itself so only clicks outside it close the menu.
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {}
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: palette)
    }
}

// MARK: - Shared pieces, used by quick settings and the Settings page

/// A label on the left and controls on the right.
struct SettingsRow<Content: View>: View {
    let label: String
    let color: Color
    var labelWidth: CGFloat = 78
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(color)
                .frame(width: labelWidth, alignment: .leading)
                // Chips have 4pt of vertical padding, so this lines the label up with the first row.
                .padding(.top, 4)
            content()
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
    }
}

struct FontPicker: View {
    let palette: ThemePalette
    let choices: [FontChoice]
    let selectedFont: String
    let randomFontName: String
    let onSelect: (FontChoice) -> Void
    let onRandom: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    private var isRandomSelected: Bool {
        !choices.contains { $0.fontName == selectedFont }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                ForEach(choices) { choice in
                    SettingsChip(title: choice.label, isSelected: choice.fontName == selectedFont, fillsWidth: true, palette: palette) {
                        onSelect(choice)
                    }
                }
                SettingsChip(title: "Random", isSelected: isRandomSelected, fillsWidth: true, palette: palette) {
                    onRandom()
                }
            }
            if isRandomSelected {
                Text(randomFontName.isEmpty ? selectedFont : randomFontName)
                    .font(.system(size: 11))
                    .foregroundColor(palette.text.color.opacity(0.62))
                    .lineLimit(1)
                    .padding(.leading, 8)
            }
        }
    }
}

struct SizePicker: View {
    let palette: ThemePalette
    @Binding var fontSize: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            ForEach(FontCatalog.sizes, id: \.self) { size in
                SettingsChip(title: "\(Int(size))", isSelected: size == fontSize, palette: palette) {
                    fontSize = size
                }
            }
        }
    }
}

struct ThemePicker: View {
    let palette: ThemePalette
    @Binding var theme: AppTheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppTheme.allCases) { option in
                SettingsChip(title: option.label, isSelected: option == theme, swatch: option, palette: palette) {
                    theme = option
                }
            }
        }
    }
}

struct NavStylePicker: View {
    let palette: ThemePalette
    @Binding var navStyle: NavStyle

    var body: some View {
        HStack(spacing: 4) {
            ForEach(NavStyle.allCases) { option in
                SettingsChip(title: option.label, isSelected: option == navStyle, palette: palette) {
                    navStyle = option
                }
            }
        }
    }
}

struct SettingsChip: View {
    let title: String
    let isSelected: Bool
    var fillsWidth = false
    var swatch: AppTheme? = nil
    let palette: ThemePalette
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let primary = palette.text.color
        Button(action: action) {
            HStack(spacing: 5) {
                if let swatch {
                    ThemeSwatch(theme: swatch)
                }
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundColor(isSelected || isHovering ? primary : primary.opacity(0.62))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? palette.chipSelected.color : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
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

/// A small dot showing a theme's page colour. System shows light and dark halves.
private struct ThemeSwatch: View {
    let theme: AppTheme

    var body: some View {
        ZStack {
            if theme == .system {
                Circle().fill(ResolvedTheme.light.palette.background.color)
                Circle()
                    .trim(from: 0, to: 0.5)
                    .fill(ResolvedTheme.dark.palette.background.color)
                    .rotationEffect(.degrees(-90))
            } else {
                Circle().fill(theme.resolved(systemIsDark: false).palette.background.color)
            }
            Circle().strokeBorder(Color.gray.opacity(0.5), lineWidth: 0.5)
        }
        .frame(width: 10, height: 10)
    }
}
