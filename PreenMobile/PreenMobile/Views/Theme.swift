// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension Color {
    static let onAccent = Color("OnAccent")
    /// Only for what runs out soon.
    static let warn = Color("Warn")
    static let danger = Color("Danger")
    static let muted = Color("Muted")
    static let faint = Color("Faint")
    /// Behind quiet buttons and fields; a step lighter on a dark sheet.
    static let fill = Color(uiColor: UIColor { traits in
        guard traits.userInterfaceStyle == .dark else { return UIColor(red: 0.945, green: 0.949, blue: 0.969, alpha: 1) }
        return traits.userInterfaceLevel == .elevated
            ? UIColor(red: 0.165, green: 0.173, blue: 0.212, alpha: 1)
            : UIColor(red: 0.106, green: 0.114, blue: 0.153, alpha: 1)
    })
}

/// The one wide button of a screen.
struct MainButtonStyle: ButtonStyle {
    var isQuiet = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(isQuiet ? Color.primary : .onAccent)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(isQuiet ? Color.fill : .accentColor, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

extension View {
    /// Soft groups on the plain background of the other pages.
    func quietGroups() -> some View {
        listStyle(.insetGrouped)
            .listSectionSpacing(18)
            .scrollContentBackground(.hidden)
            .modifier(ReadableMargins())
            .background(Color(.systemBackground))
    }

    /// A column in the middle, where the screen is wider than text should be.
    func readableColumn() -> some View {
        frame(maxWidth: ReadableMargins.width).frame(maxWidth: .infinity)
    }
}

/// Keeps the rows of a list in the middle of a wide screen.
private struct ReadableMargins: ViewModifier {
    static let width: CGFloat = 680
    @Environment(\.horizontalSizeClass) private var width
    @State private var side: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // A narrow screen keeps the margins of iOS.
            .contentMargins(.horizontal, width == .regular ? max(16, side) : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { ($0.size.width - Self.width) / 2 } action: { side = $0 }
    }
}

/// A small capsule at the end of a row.
struct PillButtonStyle: ButtonStyle {
    var color = Color.accentColor
    /// In a filled group, where the usual background would not show.
    var isOnFill = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(color)
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .background(isOnFill ? color.opacity(0.12) : .fill, in: .capsule)
            .padding(.vertical, 4)
            .contentShape(.rect)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.45)
    }
}

/// A plain text button with room for a finger.
struct TextButtonStyle: ButtonStyle {
    var color = Color.accentColor
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.45)
    }
}

/// The round symbol of the plus, gear and close buttons.
struct RoundSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Color.primary)
            .frame(width: 44, height: 44)
            .background(Color.fill, in: .circle)
            .contentShape(.circle)
    }
}

struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { RoundSymbol(name: "xmark") }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Kapat"))
    }
}
