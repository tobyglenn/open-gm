import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
#else
import UIKit
typealias PlatformColor = UIColor
#endif

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
    var title: String { self == .system ? "Match Mac" : rawValue.capitalized }
    var colorScheme: ColorScheme? { self == .system ? nil : self == .light ? .light : .dark }
}

/// The app's colors. "Original" keeps the exact colors Open GM started with. Every other theme is one hue
/// run through the same lightness steps, so text and buttons stay equally readable in all of them.
enum AppBackgroundPalette: String, CaseIterable, Identifiable {
    case original, forest, emerald, ocean, cobalt, amethyst, crimson, amber, slate

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// Hue in degrees, and how strongly it colors the surfaces and the accent.
    private var tone: (hue: Double, surface: Double, accent: Double) {
        switch self {
        case .original: (255, 0.018, 0)
        case .forest: (150, 0.030, 0.17)
        case .emerald: (178, 0.032, 0.13)
        case .ocean: (225, 0.036, 0.13)
        case .cobalt: (264, 0.050, 0.15)
        case .amethyst: (302, 0.050, 0.15)
        case .crimson: (12, 0.040, 0.16)
        case .amber: (70, 0.030, 0.15)
        case .slate: (255, 0.008, 0.03)
        }
    }

    private func surface(light: Double, dark: Double, original: UInt32) -> Color {
        let t = tone
        return dynamicColor(light: oklch(light, t.surface * (light > 0.98 ? 0.15 : 0.45), t.hue),
                            dark: self == .original ? hex(original) : oklch(dark, t.surface, t.hue))
    }

    var sidebarBackground: Color { surface(light: 0.935, dark: 0.200, original: 0x0F151D) }
    var barBackground: Color { surface(light: 0.955, dark: 0.225, original: 0x141B24) }
    var detailBackground: Color { surface(light: 0.970, dark: 0.170, original: 0x0B1117) }
    var cardSurface: Color { surface(light: 0.995, dark: 0.232, original: 0x141B24) }
    var cardSurfaceAlt: Color { surface(light: 0.945, dark: 0.290, original: 0x1E2734) }
    var cardBorder: Color { surface(light: 0.880, dark: 0.345, original: 0x2C3848) }

    var accent: Color {
        self == .original ? MacTheme.green : dynamicColor(light: oklch(0.50, tone.accent, tone.hue), dark: oklch(0.76, tone.accent, tone.hue))
    }
    var consoleText: Color { dynamicColor(light: oklch(0.36, tone.surface, tone.hue), dark: oklch(0.86, tone.surface, tone.hue)) }
}

/// Colors with a fixed meaning. They stay the same in every theme, and are darker in light mode so they stay readable.
enum MacTheme {
    static let green = dynamicColor(light: hex(0x15803D), dark: hex(0x22C55E))
    static let blue = dynamicColor(light: hex(0x1D4ED8), dark: hex(0x60A5FA))
    static let amber = dynamicColor(light: hex(0xB45309), dark: hex(0xF59E0B))
    static let red = dynamicColor(light: hex(0xB91C1C), dark: hex(0xF87171))
    static let muted = dynamicColor(light: hex(0x4B5563), dark: hex(0xAAB6C4))
    /// Text on top of any filled color above, or on the accent.
    static let ink = dynamicColor(light: .white, dark: hex(0x0B1117))
}

private func dynamicColor(light: PlatformColor, dark: PlatformColor) -> Color {
    #if os(macOS)
    Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    #else
    Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    #endif
}

private func sRGB(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> PlatformColor {
    #if os(macOS)
    NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    #else
    UIColor(red: red, green: green, blue: blue, alpha: 1)
    #endif
}

private func hex(_ v: UInt32) -> PlatformColor {
    sRGB(CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255)
}

/// OKLCH: equal lightness looks equally light in every hue.
private func oklch(_ l: Double, _ c: Double, _ hue: Double) -> PlatformColor {
    let a = c * cos(hue * .pi / 180), b = c * sin(hue * .pi / 180)
    let x = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
    let y = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
    let z = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
    func channel(_ v: Double) -> CGFloat {
        let v = min(max(v, 0), 1)
        return CGFloat(v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)
    }
    return sRGB(channel(4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z),
                channel(-1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z),
                channel(-0.0041960863 * x - 0.7034186147 * y + 1.7076147010 * z))
}

private struct GMPaletteKey: EnvironmentKey {
    static let defaultValue: AppBackgroundPalette = .original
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
        Page {
            MacCard(title: "Color") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 16) {
                    ForEach(AppBackgroundPalette.allCases) { ThemeTile(option: $0, selected: $0 == palette) { option in
                        withAnimation(.easeInOut(duration: 0.2)) { palette = option }
                    } }
                }
            }
            MacCard {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Light or dark").gmHeading()
                        Text("Match Mac follows your Mac's own setting.").font(.callout).foregroundStyle(MacTheme.muted)
                    }
                    Spacer()
                    GMSegment(selection: $appearance, options: AppAppearanceMode.allCases.map { ($0, $0.title) }).frame(width: 290)
                }
            }
        }
    }
}

/// A small picture of the app in one theme.
private struct ThemeTile: View {
    let option: AppBackgroundPalette
    let selected: Bool
    let choose: (AppBackgroundPalette) -> Void

    var body: some View {
        Button { choose(option) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 5) {
                        RoundedRectangle(cornerRadius: 3).fill(option.accent).frame(width: 12, height: 12)
                        ForEach([26, 20, 23], id: \.self) { Capsule().fill(Color.primary.opacity(0.22)).frame(width: $0, height: 3) }
                    }
                    .padding(9).frame(width: 46, alignment: .leading).frame(maxHeight: .infinity, alignment: .top).background(option.sidebarBackground)
                    VStack(spacing: 0) {
                        option.barBackground.frame(height: 13)
                        VStack(alignment: .leading, spacing: 6) {
                            LoadStack(fraction: 0.45, color: option.accent, plates: 14, height: 14)
                            Capsule().fill(option.accent).frame(width: 30, height: 7)
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(option.cardSurface, in: RoundedRectangle(cornerRadius: 5)).padding(8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(option.detailBackground)
                }
                .frame(height: 78).environment(\.gmPalette, option)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(option.cardBorder, lineWidth: 1))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? option.accent : .clear, lineWidth: 2))
                HStack(spacing: 5) {
                    Text(option.title).font(.callout.weight(selected ? .semibold : .regular))
                    if selected { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(option.accent) }
                }.padding(.leading, 4)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
