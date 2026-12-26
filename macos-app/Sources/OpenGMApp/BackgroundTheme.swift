import AppKit
import SwiftUI

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Adaptive Light/Dark color palettes that tint both the left sidebar rail and right content pane
/// with distinct, harmonious shades of the chosen color.
enum AppBackgroundPalette: String, CaseIterable, Identifiable {
    case forest
    case emerald
    case ocean
    case cobalt
    case crimson
    case amethyst
    case amber
    case slate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forest: "Forest"
        case .emerald: "Emerald"
        case .ocean: "Ocean"
        case .cobalt: "Cobalt"
        case .crimson: "Crimson"
        case .amethyst: "Amethyst"
        case .amber: "Amber"
        case .slate: "Slate"
        }
    }

    var subtitle: String {
        switch self {
        case .forest: "Sage & moss"
        case .emerald: "Mint & pine"
        case .ocean: "Coastal teal"
        case .cobalt: "Sapphire blue"
        case .crimson: "Ruby & coral"
        case .amethyst: "Royal violet"
        case .amber: "Gold & bronze"
        case .slate: "Cool graphite"
        }
    }

    private typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)

    private static func dynamic(light: RGB, dark: RGB, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            let a = isDark ? darkAlpha : lightAlpha
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: a)
        })
    }

    var accent: Color {
        switch self {
        case .forest: Color(red: 0.14, green: 0.72, blue: 0.36)
        case .emerald: Color(red: 0.09, green: 0.68, blue: 0.56)
        case .ocean: Color(red: 0.06, green: 0.62, blue: 0.78)
        case .cobalt: Color(red: 0.22, green: 0.50, blue: 0.96)
        case .crimson: Color(red: 0.90, green: 0.26, blue: 0.28)
        case .amethyst: Color(red: 0.55, green: 0.34, blue: 0.94)
        case .amber: Color(red: 0.92, green: 0.58, blue: 0.10)
        case .slate: Color(red: 0.42, green: 0.49, blue: 0.59)
        }
    }

    /// Deeper/richer shade for the left sidebar rail.
    var sidebarBackground: Color {
        switch self {
        case .forest: Self.dynamic(light: (0.82, 0.93, 0.83), dark: (0.07, 0.14, 0.09))
        case .emerald: Self.dynamic(light: (0.80, 0.94, 0.89), dark: (0.06, 0.16, 0.15))
        case .ocean: Self.dynamic(light: (0.79, 0.92, 0.96), dark: (0.06, 0.14, 0.20))
        case .cobalt: Self.dynamic(light: (0.82, 0.88, 0.98), dark: (0.07, 0.12, 0.24))
        case .crimson: Self.dynamic(light: (0.98, 0.83, 0.85), dark: (0.20, 0.08, 0.12))
        case .amethyst: Self.dynamic(light: (0.89, 0.84, 0.98), dark: (0.14, 0.09, 0.23))
        case .amber: Self.dynamic(light: (0.98, 0.89, 0.75), dark: (0.19, 0.13, 0.07))
        case .slate: Self.dynamic(light: (0.87, 0.89, 0.93), dark: (0.09, 0.11, 0.14))
        }
    }

    /// Complementary shade for the right content pane.
    var detailBackground: Color {
        switch self {
        case .forest: Self.dynamic(light: (0.91, 0.97, 0.91), dark: (0.10, 0.19, 0.12))
        case .emerald: Self.dynamic(light: (0.90, 0.97, 0.95), dark: (0.09, 0.22, 0.19))
        case .ocean: Self.dynamic(light: (0.89, 0.96, 0.99), dark: (0.08, 0.19, 0.27))
        case .cobalt: Self.dynamic(light: (0.91, 0.94, 0.99), dark: (0.10, 0.16, 0.31))
        case .crimson: Self.dynamic(light: (0.99, 0.92, 0.93), dark: (0.26, 0.11, 0.15))
        case .amethyst: Self.dynamic(light: (0.94, 0.91, 0.99), dark: (0.19, 0.12, 0.30))
        case .amber: Self.dynamic(light: (0.99, 0.95, 0.88), dark: (0.25, 0.17, 0.09))
        case .slate: Self.dynamic(light: (0.94, 0.95, 0.97), dark: (0.12, 0.14, 0.19))
        }
    }

    private var detailSecondary: Color {
        switch self {
        case .forest: Self.dynamic(light: (0.95, 0.98, 0.95), dark: (0.07, 0.15, 0.10))
        case .emerald: Self.dynamic(light: (0.95, 0.99, 0.98), dark: (0.07, 0.17, 0.17))
        case .ocean: Self.dynamic(light: (0.94, 0.98, 1.00), dark: (0.06, 0.15, 0.22))
        case .cobalt: Self.dynamic(light: (0.95, 0.97, 1.00), dark: (0.08, 0.13, 0.25))
        case .crimson: Self.dynamic(light: (1.00, 0.96, 0.96), dark: (0.20, 0.09, 0.13))
        case .amethyst: Self.dynamic(light: (0.97, 0.95, 1.00), dark: (0.15, 0.10, 0.24))
        case .amber: Self.dynamic(light: (1.00, 0.97, 0.93), dark: (0.20, 0.14, 0.08))
        case .slate: Self.dynamic(light: (0.97, 0.98, 0.99), dark: (0.10, 0.12, 0.16))
        }
    }

    var detailGradient: LinearGradient {
        LinearGradient(
            colors: [detailBackground, detailSecondary],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var cardSurface: Color {
        switch self {
        case .forest: Self.dynamic(light: (1, 1, 1), dark: (0.13, 0.24, 0.16), lightAlpha: 0.80, darkAlpha: 0.90)
        case .emerald: Self.dynamic(light: (1, 1, 1), dark: (0.12, 0.27, 0.24), lightAlpha: 0.80, darkAlpha: 0.90)
        case .ocean: Self.dynamic(light: (1, 1, 1), dark: (0.11, 0.24, 0.33), lightAlpha: 0.80, darkAlpha: 0.90)
        case .cobalt: Self.dynamic(light: (1, 1, 1), dark: (0.13, 0.21, 0.38), lightAlpha: 0.80, darkAlpha: 0.90)
        case .crimson: Self.dynamic(light: (1, 1, 1), dark: (0.32, 0.14, 0.20), lightAlpha: 0.80, darkAlpha: 0.90)
        case .amethyst: Self.dynamic(light: (1, 1, 1), dark: (0.24, 0.16, 0.37), lightAlpha: 0.80, darkAlpha: 0.90)
        case .amber: Self.dynamic(light: (1, 1, 1), dark: (0.31, 0.22, 0.12), lightAlpha: 0.82, darkAlpha: 0.90)
        case .slate: Self.dynamic(light: (1, 1, 1), dark: (0.16, 0.19, 0.25), lightAlpha: 0.84, darkAlpha: 0.92)
        }
    }

    var cardSurfaceAlt: Color {
        switch self {
        case .forest: Self.dynamic(light: (0.94, 0.98, 0.94), dark: (0.16, 0.29, 0.20))
        case .emerald: Self.dynamic(light: (0.93, 0.98, 0.96), dark: (0.15, 0.32, 0.28))
        case .ocean: Self.dynamic(light: (0.93, 0.97, 0.99), dark: (0.14, 0.29, 0.39))
        case .cobalt: Self.dynamic(light: (0.94, 0.96, 0.99), dark: (0.16, 0.26, 0.44))
        case .crimson: Self.dynamic(light: (0.99, 0.94, 0.95), dark: (0.37, 0.17, 0.24))
        case .amethyst: Self.dynamic(light: (0.96, 0.94, 0.99), dark: (0.29, 0.20, 0.43))
        case .amber: Self.dynamic(light: (0.99, 0.96, 0.91), dark: (0.36, 0.26, 0.15))
        case .slate: Self.dynamic(light: (0.95, 0.96, 0.98), dark: (0.20, 0.24, 0.31))
        }
    }

    var cardBorder: Color {
        accent.opacity(0.30)
    }

    var consoleText: Color {
        Self.dynamic(light: (0.10, 0.24, 0.16), dark: (0.78, 0.91, 0.83))
    }
}

private struct GMPaletteKey: EnvironmentKey {
    static let defaultValue: AppBackgroundPalette = .forest
}

extension EnvironmentValues {
    var gmPalette: AppBackgroundPalette {
        get { self[GMPaletteKey.self] }
        set { self[GMPaletteKey.self] = newValue }
    }
}

struct OpenGMSettingsView: View {
    @Binding var palette: AppBackgroundPalette
    @Binding var appearance: AppAppearanceMode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.primary)
                    Text("Customize Open GM's background color theme and Light/Dark appearance.")
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Background Color")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("Tints both the left sidebar rail and the right content area with complementary shades. Adapts automatically to Light and Dark mode.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
                        ForEach(AppBackgroundPalette.allCases) { option in
                            let isSelected = option == palette
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    palette = option
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 0) {
                                        option.sidebarBackground
                                            .frame(width: 48)
                                            .overlay(alignment: .topLeading) {
                                                VStack(alignment: .leading, spacing: 4) {
                                                    RoundedRectangle(cornerRadius: 2)
                                                        .fill(option.accent)
                                                        .frame(width: 24, height: 5)
                                                    RoundedRectangle(cornerRadius: 2)
                                                        .fill(.secondary.opacity(0.35))
                                                        .frame(width: 18, height: 4)
                                                    RoundedRectangle(cornerRadius: 2)
                                                        .fill(.secondary.opacity(0.25))
                                                        .frame(width: 22, height: 4)
                                                }
                                                .padding(7)
                                            }
                                        Rectangle()
                                            .fill(option.accent.opacity(0.22))
                                            .frame(width: 1)
                                        option.detailBackground
                                            .overlay(alignment: .topLeading) {
                                                VStack(alignment: .leading, spacing: 5) {
                                                    RoundedRectangle(cornerRadius: 4)
                                                        .fill(option.cardSurface)
                                                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(option.cardBorder, lineWidth: 0.6))
                                                        .frame(height: 18)
                                                    HStack(spacing: 5) {
                                                        RoundedRectangle(cornerRadius: 3)
                                                            .fill(option.accent.opacity(0.75))
                                                            .frame(width: 28, height: 10)
                                                        RoundedRectangle(cornerRadius: 3)
                                                            .fill(option.cardSurface)
                                                            .frame(height: 10)
                                                    }
                                                }
                                                .padding(8)
                                            }
                                    }
                                    .frame(height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(option.accent.opacity(0.35), lineWidth: 1)
                                    )

                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(option.accent)
                                            .frame(width: 10, height: 10)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(option.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text(option.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(option.accent)
                                                .font(.system(size: 16))
                                        }
                                    }
                                }
                                .padding(10)
                                .background(
                                    isSelected ? option.accent.opacity(0.14) : palette.cardSurfaceAlt,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(isSelected ? option.accent : palette.cardBorder, lineWidth: isSelected ? 2 : 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Divider().overlay(palette.cardBorder)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Appearance Mode")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Follow macOS Light/Dark mode or lock this app to Light or Dark.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Appearance", selection: $appearance) {
                            ForEach(AppAppearanceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 270)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(palette.cardBorder, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .padding(26)
            .frame(maxWidth: 1100, alignment: .leading)
        }
    }
}
