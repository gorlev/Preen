// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

enum LicensesWindow {
    static let id = "licenses"
}

/// The licenses of the software built into Preen, from the bundled
/// ThirdPartyLicenses.txt (made by scripts/third_party_licenses.py).
struct LicensesView: View {
    private let text: String = {
        guard let url = Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "Lisans metni bulunamadı.")
        }
        return text
    }()

    var body: some View {
        ReadOnlyTextView(text: text)
            .navigationTitle("Üçüncü Taraf Lisansları")
    }
}

/// A selectable, searchable (⌘F) plain text view. SwiftUI's Text would lay out
/// the whole 600 KB file at once; NSTextView only lays out what is visible.
private struct ReadOnlyTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .textColor
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.string = text
        textView.setAccessibilityLabel(String(localized: "Üçüncü Taraf Lisansları"))
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
