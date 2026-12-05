import SwiftUI

/// The icon, the title, or both, for one bottom bar item.
struct NavItemLabel: View {
    let icon: String
    let title: String
    let style: NavStyle

    var body: some View {
        HStack(spacing: 5) {
            if style.showsIcon {
                Image(systemName: icon)
            }
            if style.showsTitle {
                Text(title)
            }
        }
        .font(.system(size: 13))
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

/// The panel that opens above the bottom bar's Settings button.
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
    @Binding var navStyle: NavStyle
    @Binding var backspaceDisabled: Bool

    let onSelectFont: (FontChoice) -> Void
    let onRandomFont: () -> Void
    let onToggleFullscreen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let fontColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    private var isRandomSelected: Bool {
        !fontChoices.contains { $0.fontName == selectedFont }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Font") {
                VStack(alignment: .leading, spacing: 6) {
                    LazyVGrid(columns: fontColumns, alignment: .leading, spacing: 4) {
                        ForEach(fontChoices) { choice in
                            chip(choice.label, isSelected: choice.fontName == selectedFont, fillsWidth: true) {
                                onSelectFont(choice)
                            }
                        }
                        chip("Random", isSelected: isRandomSelected, fillsWidth: true) {
                            onRandomFont()
                        }
                    }
                    if isRandomSelected {
                        Text(randomFontName.isEmpty ? selectedFont : randomFontName)
                            .font(.system(size: 11))
                            .foregroundColor(secondaryColor)
                            .lineLimit(1)
                            .padding(.leading, 8)
                    }
                }
            }

            Divider()

            row("Size") {
                HStack(spacing: 4) {
                    ForEach(FontCatalog.sizes, id: \.self) { size in
                        chip("\(Int(size))", isSelected: size == fontSize) {
                            fontSize = size
                        }
                    }
                }
            }

            Divider()

            row("Theme") {
                HStack(spacing: 4) {
                    ForEach(AppTheme.allCases) { option in
                        chip(option.label, isSelected: option == theme, swatch: option) {
                            theme = option
                        }
                    }
                }
            }

            Divider()

            row("Bar") {
                HStack(spacing: 4) {
                    ForEach(NavStyle.allCases) { option in
                        chip(option.label, isSelected: option == navStyle) {
                            navStyle = option
                        }
                    }
                }
            }

            if showsBackspace {
                Divider()

                row("Backspace") {
                    HStack(spacing: 4) {
                        chip("On", isSelected: !backspaceDisabled) {
                            backspaceDisabled = false
                        }
                        chip("Off", isSelected: backspaceDisabled) {
                            backspaceDisabled = true
                        }
                    }
                }
            }

            Divider()

            row("Fullscreen") {
                chip(isFullscreen ? "Exit fullscreen" : "Enter fullscreen", isSelected: false) {
                    onToggleFullscreen()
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

    private var primaryColor: Color { palette.text.color }
    private var secondaryColor: Color { palette.text.color.opacity(0.62) }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(secondaryColor)
                .frame(width: 78, alignment: .leading)
                // Chips have 4pt of vertical padding, so this lines the label up with the first row.
                .padding(.top, 4)
            content()
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
    }

    private func chip(
        _ title: String,
        isSelected: Bool,
        fillsWidth: Bool = false,
        swatch: AppTheme? = nil,
        action: @escaping () -> Void
    ) -> some View {
        SettingsChip(
            title: title,
            isSelected: isSelected,
            fillsWidth: fillsWidth,
            swatch: swatch,
            textColor: isSelected ? primaryColor : secondaryColor,
            hoverTextColor: primaryColor,
            selectedBackground: palette.chipSelected.color,
            action: action
        )
    }
}

private struct SettingsChip: View {
    let title: String
    let isSelected: Bool
    let fillsWidth: Bool
    let swatch: AppTheme?
    let textColor: Color
    let hoverTextColor: Color
    let selectedBackground: Color
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
            .foregroundColor(isHovering ? hoverTextColor : textColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? selectedBackground : Color.clear)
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
