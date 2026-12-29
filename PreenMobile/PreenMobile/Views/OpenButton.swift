// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// "Aç" for an installed app, or nothing for one that Preen cannot open.
struct OpenButton: View {
    enum Look { case pill, main, quiet }

    let app: ManagedApp
    let look: Look
    @Environment(\.openURL) private var openURL
    @State private var hasFailed = false

    static func isShown(for app: ManagedApp, at now: Date) -> Bool {
        app.openURL != nil && !app.isPreen && app.expiresAt.map { $0 > now } ?? true
    }

    var body: some View {
        Group {
            switch look {
            case .pill: button.buttonStyle(PillButtonStyle())
            case .main: button.buttonStyle(MainButtonStyle())
            case .quiet: button.buttonStyle(MainButtonStyle(isQuiet: true))
            }
        }
        .accessibilityLabel(Text("\(app.name), aç"))
        .alert("Uygulama açılamadı", isPresented: $hasFailed) {} message: {
            Text("Ana ekrandan açmayı deneyin.")
        }
    }

    private var button: some View {
        Button("Aç") {
            guard let url = app.openURL else { return }
            openURL(url) { hasFailed = !$0 }
        }
    }
}

/// Two wide buttons side by side, or below each other in very large text.
struct ButtonPair<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout { content }
    }
}
