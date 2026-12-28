// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The licenses of the software built into Preen (ThirdPartyLicenses.txt).
struct LicensesView: View {
    var body: some View {
        LongTextView(text: Self.text)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Üçüncü Taraf Lisansları")
            .navigationBarTitleDisplayMode(.inline)
    }

    private static var text: String {
        guard let url = Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "Lisans metni bulunamadı.")
        }
        return text
    }
}

/// SwiftUI's Text would lay out the whole 600 KB file at once; UITextView only
/// lays out what is visible.
private struct LongTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.font = .preferredFont(forTextStyle: .footnote)
        view.adjustsFontForContentSizeCategory = true
        view.isFindInteractionEnabled = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}
}
