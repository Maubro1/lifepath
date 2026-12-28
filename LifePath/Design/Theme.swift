import Core
import SwiftUI
import UIKit

extension UIColor {
    /// A colour that follows the appearance: `light` in light mode, `dark` in dark mode.
    convenience init(_ h: Hex) {
        self.init { $0.userInterfaceStyle == .dark ? UIColor(rgb: h.dark) : UIColor(rgb: h.light) }
    }

    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    static let page = Color(UIColor(Palette.page))
    static let card = Color(UIColor(Palette.card))
    static let inset = Color(UIColor(Palette.inset))
    static let ink = Color(UIColor(Palette.text))
    static let muted = Color(UIColor(Palette.muted))
    static let satsuma = Color(UIColor(Palette.satsuma))
    static let sunlight = Color(UIColor(Palette.sunlight))
    static let dusk = Color(UIColor(Palette.dusk))
    static let earth = Color(UIColor(Palette.earth))
    static let tripLine = Color(UIColor(Palette.line))
}

extension Font {
    /// Bricolage Grotesque for big numbers and titles; scales with Dynamic Type like `style`.
    static func display(_ size: CGFloat, relativeTo style: Font.TextStyle = .title) -> Font {
        // The variable font's default instance: display optical size, ExtraBold.
        .custom("BricolageGrotesque-96ptExtraBold", size: size, relativeTo: style)
    }
}

/// A list row: its title with the value underneath, the same in every list of LifePath.
struct InfoRow<Value: View>: View {
    let title: String
    @ViewBuilder var value: Value
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(Color.ink)
            value.font(.subheadline).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Two short facts beside each other, or below each other with large text.
struct InfoPair: View {
    let first: InfoRow<Text>, second: InfoRow<Text>
    init(_ first: InfoRow<Text>, _ second: InfoRow<Text>) { self.first = first; self.second = second }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { first; second }
            VStack(spacing: 10) { first; second }
        }
    }
}

/// A list of paper cards on the page colour, for the windows that open over a screen.
struct PaperList<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        List { Group { content }.listRowBackground(Color.card) }
            .scrollContentBackground(.hidden)
            .background(Color.page)
            .closeToTitle()
    }
}

extension View {
    /// A window's first card close under its title.
    func closeToTitle() -> some View { contentMargins(.top, 8, for: .scrollContent) }
    /// A control that is a shape of its own (a switch of two or three, a filled button) stands on the page, not in a card.
    func withoutCard() -> some View { listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden) }
    /// The line under a row starts at its left edge, also when the row begins with a picture.
    func fullSeparator() -> some View { alignmentGuide(.listRowSeparatorLeading) { $0[.leading] } }
}

extension InfoRow where Value == Text {
    init(_ title: String, value: String) { self.init(title: title) { Text(value) } }
}

/// Two buttons beside each other in a card: the main one filled, the other calm.
struct PillButton: ButtonStyle {
    let main: Bool
    var danger = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(main ? Color.page : Color.ink)
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 46)
            .background(danger ? Color(UIColor(Palette.cherry)) : main ? Color.satsuma : Color.inset, in: .capsule)
            .contentShape(.capsule)
            .opacity(enabled ? configuration.isPressed ? 0.7 : 1 : 0.5)
    }
}

/// The appearance chosen in Settings.
enum Appearance: String, CaseIterable {
    case system, light, dark
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
    var label: String { rawValue.capitalized }
}
