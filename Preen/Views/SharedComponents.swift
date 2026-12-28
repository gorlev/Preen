// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Rounded-rect app icon placeholder rendered from an SF Symbol + tint. Used
/// for apps whose source gives no icon; it stands in for the app's own artwork,
/// so it is content, not chrome.
struct AppIconView: View {
    let symbol: String
    let tintHex: String
    var size: CGFloat = 44

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(Color(hex: tintHex).gradient)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// App icon that loads a remote image when available, falling back to the
/// SF Symbol placeholder while loading or on failure.
struct RemoteIcon: View {
    let url: URL?
    let symbol: String
    let tintHex: String
    var size: CGFloat = 44

    var body: some View {
        if let url {
            CachedAsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                                .strokeBorder(.separator, lineWidth: 0.5)
                        )
                        .accessibilityHidden(true)
                } else {
                    AppIconView(symbol: symbol, tintHex: tintHex, size: size)
                }
            }
            .frame(width: size, height: size)
        } else {
            AppIconView(symbol: symbol, tintHex: tintHex, size: size)
        }
    }
}

/// The top of a detail pane: artwork, a title, a subtitle and the pane's
/// main actions, laid out like the header of an App Store product page.
struct DetailHeader<Icon: View, Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let icon: Icon
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            icon
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) { actions }
                    .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

/// A form row that opens and closes the rows below it, with a word on what
/// they hold. The whole row can be clicked.
struct DisclosureRow: View {
    let title: LocalizedStringKey
    let summary: String
    @Binding var isOpen: Bool

    var body: some View {
        Button {
            withAnimation(.snappy) { isOpen.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .accessibilityHidden(true)
                Text(title)
                Spacer()
                Text(summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(isOpen ? "Açık" : "Kapalı"))
    }
}

/// A value that people may want to copy (UDID, bundle identifier, team id).
struct CopyableValue: View {
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Text(value)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Button {
                copyToPasteboard(value)
            } label: {
                Label("Kopyala", systemImage: "doc.on.doc")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Panoya kopyala")
        }
    }
}

/// Shown in the detail column when nothing is selected.
struct NoSelectionView: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage)
    }
}

func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Byte-count formatting shared across views.
func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// User-facing text for any error.
func describe(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

extension View {
    /// Opens a window or sheet calm: no control gets keyboard focus (and so no
    /// focus ring or blinking cursor) until the user clicks or presses Tab.
    func noInitialFocus() -> some View {
        background(InitialFocusClearer())
    }

    /// Lets a sheet or settings tab grow to fit its content instead of
    /// stretching to a fixed size.
    func fitsContent() -> some View {
        fixedSize(horizontal: false, vertical: true)
    }

    /// Lets Escape close a sheet whose only button is a default "Done"
    /// button. A view can hold one keyboard shortcut, so an invisible cancel
    /// button carries Escape; it is hidden from VoiceOver, which reaches the
    /// visible button instead.
    func dismissesOnEscape(_ action: @escaping () -> Void) -> some View {
        background {
            Button("Kapat", action: action)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

private struct InitialFocusClearer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(nil)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// A native search field for a column's toolbar. SwiftUI's `.searchable`
/// always moves to the window's trailing edge, over the detail column; this
/// keeps search over the list it filters. Option-Command-F focuses it.
struct ToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 170).isActive = true
        field.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        context.coordinator.installShortcut(for: field)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
    }

    static func dismantleNSView(_ field: NSSearchField, coordinator: Coordinator) {
        coordinator.removeShortcut()
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        private var monitor: Any?

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }

        func installShortcut(for field: NSSearchField) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak field] event in
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags == [.command, .option], event.charactersIgnoringModifiers == "f",
                      let field, field.window == event.window else { return event }
                field.window?.makeFirstResponder(field)
                return nil
            }
        }

        func removeShortcut() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// A "Platform" form row that reads iOS or tvOS from the app's .ipa when it
/// appears (remotely for source apps, so it may take a moment).
struct PlatformRow: View {
    let id: AnyHashable
    let load: () async -> AppPlatform?
    @State private var platform: AppPlatform?
    @State private var isLoading = true

    var body: some View {
        LabeledContent("Platform") {
            if isLoading {
                ProgressView().controlSize(.small)
            } else if let platform {
                Text(verbatim: platform.label)
            } else {
                Text("Bilinmiyor").foregroundStyle(.secondary)
            }
        }
        .task(id: id) {
            isLoading = true
            platform = await load()
            isLoading = false
        }
    }
}
