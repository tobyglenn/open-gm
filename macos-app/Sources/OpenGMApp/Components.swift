import SwiftUI

// MARK: - The pieces every page is made of

extension Text {
    /// Wide system lettering, for titles and numbers only.
    func gmHeading(_ size: CGFloat = 14) -> some View { font(.system(size: size, weight: .semibold).width(.expanded)).foregroundStyle(.primary) }
}

private struct CompactKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True on a phone, where the Hub's columns go below each other.
    var gmCompact: Bool { get { self[CompactKey.self] } set { self[CompactKey.self] = newValue } }
}

/// Side by side on a computer, below each other on a phone.
struct Columns<Content: View>: View {
    @Environment(\.gmCompact) private var compact
    var spacing: CGFloat = 16
    var align = VerticalAlignment.top
    @ViewBuilder let content: Content
    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: min(spacing, 14))) : AnyLayout(HStackLayout(alignment: align, spacing: spacing))
        layout { content }
    }
}

private struct ColumnWidth: ViewModifier {
    @Environment(\.gmCompact) private var compact
    let width: CGFloat
    let most: Bool
    func body(content: Content) -> some View {
        if compact { content.frame(maxWidth: .infinity, alignment: .leading) }
        else if most { content.frame(maxWidth: width) } else { content.frame(width: width) }
    }
}

/// Figures in one row on a computer, two by two on a phone.
struct FigureRow<Content: View>: View {
    @Environment(\.gmCompact) private var compact
    var spacing: CGFloat = 8
    @ViewBuilder let content: Content
    var body: some View {
        if compact { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: 2), alignment: .leading, spacing: 16) { content } }
        else { HStack(alignment: .top, spacing: spacing) { content } }
    }
}
extension View {
    /// A column of a set width on a computer, the whole width on a phone.
    func columnWidth(_ width: CGFloat) -> some View { modifier(ColumnWidth(width: width, most: false)) }
    func columnWidth(max width: CGFloat) -> some View { modifier(ColumnWidth(width: width, most: true)) }
}

/// The scrolling body of a page. Its title lives in the top bar.
struct Page<Content: View>: View {
    @Environment(\.gmCompact) private var compact
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(compact ? 16 : 24).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
    }
}

/// Cards side by side, all as tall as the tallest one.
struct CardRow<Content: View>: View {
    @Environment(\.gmCompact) private var compact
    @ViewBuilder let content: Content
    var body: some View {
        if compact { VStack(spacing: 14) { content } }
        else { HStack(alignment: .top, spacing: 16) { content }.fixedSize(horizontal: false, vertical: true).environment(\.cardFillsHeight, true) }
    }
}

private struct CardFillsHeightKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var cardFillsHeight: Bool { get { self[CardFillsHeightKey.self] } set { self[CardFillsHeightKey.self] = newValue } }
}

struct MacCard<Content: View>: View {
    @Environment(\.gmPalette) private var palette
    @Environment(\.cardFillsHeight) private var fills
    var title: String? = nil
    var subtitle: String? = nil
    var outlined = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).gmHeading()
                    if let subtitle { Text(subtitle).font(.callout).foregroundStyle(MacTheme.muted) }
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(outlined ? palette.accent : palette.cardBorder.opacity(0.7), lineWidth: outlined ? 1.5 : 1))
    }
}

/// A row of weight plates that fills up to the load. The last loaded plate stands taller, like the pin in a stack.
struct LoadStack: View {
    @Environment(\.gmPalette) private var palette
    let fraction: Double
    let color: Color
    var plates = 44
    var height: CGFloat = 40

    var body: some View {
        let loaded = min(plates, Int((fraction * Double(plates)).rounded()))
        HStack(alignment: .bottom, spacing: plates > 20 ? 4 : 2) {
            ForEach(0..<plates, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2)
                    .fill(i < loaded ? color : palette.cardSurfaceAlt)
                    .frame(maxWidth: .infinity).frame(height: i == loaded - 1 ? height : height * 0.7)
            }
        }
        .frame(height: height, alignment: .bottom)
        .animation(.easeOut(duration: 0.25), value: loaded)
        .accessibilityHidden(true)
    }
}

#if os(macOS)
/// What the Gym Monster is doing now: its weight, whether it is on, and the plates.
struct MachineReadout<Actions: View>: View {
    @Environment(\.gmPalette) private var palette
    let state: MachineStateSnapshot
    @ViewBuilder let actions: Actions

    private var color: Color { state.weightOn ? MacTheme.green : MacTheme.amber }
    private var known: Bool { state.reachable && state.weightKnown }
    private var perPlate: Double { state.unit.lowercased().hasPrefix("k") ? 2.5 : 5 }
    private var setup: String {
        var parts = [state.implement.capitalized, state.resistanceMode.replacingOccurrences(of: "_", with: " ").capitalized]
        if state.assistance != "zero", !state.assistance.isEmpty { parts.append(state.assistance.capitalized + " assistance") }
        if state.mode == "rowing" { parts = ["Rowing level \(state.rowingLevel)"] }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        MacCard {
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(!state.reachable ? "Your Gym Monster is not answering" : !known ? "Your Gym Monster is connected" : state.weightOn ? "Weight is on" : "Weight is off")
                        .font(.callout.weight(.semibold)).foregroundStyle(!state.reachable ? MacTheme.muted : known ? color : MacTheme.green)
                    if known { HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(state.weightValue.formatted(.number.precision(.fractionLength(0...1))))
                            .font(.system(size: 60, weight: .bold).width(.expanded).monospacedDigit()).foregroundStyle(.primary).contentTransition(.numericText())
                        Text(state.unit).font(.title3).foregroundStyle(MacTheme.muted)
                        if state.extraWeightValue > 0 {
                            Text("+\(state.extraWeightValue.formatted(.number.precision(.fractionLength(0...1)))) extra").font(.callout.weight(.semibold)).foregroundStyle(MacTheme.blue)
                        }
                    } }
                    Text(state.reachable ? (known ? setup : "Open Free Lift or a workout on it to see the weight here.") : "Check that it is on and on the same Wi-Fi as this Mac.").font(.callout).foregroundStyle(MacTheme.muted)
                }
                Spacer()
                HStack(spacing: 10) { actions }.controlSize(.large)
            }
            LoadStack(fraction: known ? state.weightValue / (perPlate * 44) : 0, color: color)
                .help("Each plate is \(perPlate.formatted()) \(state.unit).")
            if !state.pilatesBands.isEmpty {
                Text("Bands: " + state.pilatesBands.map(\.capitalized).joined(separator: ", ")).font(.callout.weight(.semibold)).foregroundStyle(.primary)
            }
            if !state.activeNote.isEmpty { Label(state.activeNote, systemImage: "note.text").font(.callout).foregroundStyle(.primary) }
        }
    }
}

#endif

struct GMButton: ButtonStyle {
    enum Kind { case primary, plain, on, danger }
    var kind: Kind = .plain
    func makeBody(configuration: Configuration) -> some View { Face(kind: kind, configuration: configuration) }

    #if os(macOS)
    private static let heights: (small: CGFloat, regular: CGFloat, large: CGFloat) = (22, 28, 38)
    #else
    private static let heights: (small: CGFloat, regular: CGFloat, large: CGFloat) = (36, 42, 48)  // big enough for a finger
    #endif

    private struct Face: View {
        @Environment(\.gmPalette) private var palette
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size
        @State private var hovering = false
        let kind: Kind
        let configuration: ButtonStyleConfiguration

        var body: some View {
            let fill = kind == .primary ? palette.accent : kind == .on ? MacTheme.green : kind == .danger ? MacTheme.red : palette.cardSurfaceAlt
            configuration.label
                .font(.system(size: size == .large ? 14 : size == .small ? 11.5 : 13, weight: kind == .plain ? .medium : .semibold))
                .foregroundStyle(kind == .plain ? Color.primary : MacTheme.ink).lineLimit(1)
                .padding(.horizontal, size == .large ? 18 : size == .small ? 9 : 12)
                .frame(minHeight: size == .large ? GMButton.heights.large : size == .small ? GMButton.heights.small : GMButton.heights.regular)
                .background(fill, in: RoundedRectangle(cornerRadius: size == .large ? 9 : 7))
                .overlay(RoundedRectangle(cornerRadius: size == .large ? 9 : 7).fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering && enabled ? 0.07 : 0)))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == GMButton {
    static var gm: GMButton { GMButton() }
    static func gm(_ kind: GMButton.Kind) -> GMButton { GMButton(kind: kind) }
}

/// One choice out of a few. Keeps its color when the window is in the background, unlike the built-in one.
struct GMSegment<Value: Hashable>: View {
    @Environment(\.gmPalette) private var palette
    @Environment(\.gmCompact) private var compact
    @Binding var selection: Value
    let options: [(Value, String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Button { selection = value } label: {
                    Text(label).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(on ? MacTheme.ink : Color.primary)
                        .padding(.horizontal, compact ? 4 : 10).frame(maxWidth: .infinity, minHeight: compact ? 38 : 26)
                        .background(on ? palette.accent : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2).background(palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct GMField: ViewModifier {
    @Environment(\.gmPalette) private var palette
    @Environment(\.gmCompact) private var compact
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).padding(.horizontal, compact ? 8 : 10).frame(minHeight: compact ? 42 : 30)
            .background(palette.detailBackground, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(palette.cardBorder, lineWidth: 1))
    }
}

extension View {
    func gmField() -> some View { modifier(GMField()) }
}

/// A switch with its label on the left and the control on the right.
struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    init(_ title: String, isOn: Binding<Bool>) { self.title = title; _isOn = isOn }
    var body: some View {
        Toggle(isOn: $isOn) { Text(title).font(.callout).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
    }
}

/// A setup section that folds down to its title and state.
struct FoldCard<Content: View>: View {
    @Environment(\.gmPalette) private var palette
    let number: Int?
    let title: String
    let state: String
    let done: Bool
    let current: Bool
    let open: Bool
    let toggle: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        MacCard(outlined: current) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    if let number {
                        Group { if done { Image(systemName: "checkmark") } else { Text("\(number)") } }
                            .font(.callout.bold()).foregroundStyle(done || current ? MacTheme.ink : MacTheme.muted)
                            .frame(width: 28, height: 28)
                            .background(done ? MacTheme.green : current ? palette.accent : palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 7))
                    }
                    Text(title).gmHeading().opacity(done && !open ? 0.7 : 1)
                    Spacer()
                    Text(state).font(.callout).foregroundStyle(done ? MacTheme.green : current ? palette.accent : MacTheme.muted)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(MacTheme.muted).rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(title), \(state)").accessibilityHint(open ? "Folds this section" : "Opens this section")
            if open { content }
        }
    }
}

struct StatusPill: View {
    let label: String
    let color: Color
    var body: some View {
        Text(label).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct FieldBlock<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(MacTheme.muted)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
