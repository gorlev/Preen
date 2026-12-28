// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import SwiftUI

/// Two made-up sources with everything a source can have.
@MainActor
enum SampleStore {
    static let address = URL(string: "https://ornek.example/kaynak.json")!
    static let filmID = "org.example.film"
    static let filmAppID = UUID()

    static var sources: [Source] {
        [Source(name: "Örnek Kaynak", identifier: "org.example.one", sourceURL: address, iconURL: SampleArt.icon("shippingbox.fill", 0.63),
                tintHex: "4A5BE6",
                apps: [
                    app("Film Rafı", filmID, "2.4", "İzlediklerinizi tek yerde tutun", "entertainment", SampleIcon.film.url, hue: 0.47),
                    app("Not Defteri", "org.example.notes", "3.1", "Hızlı ve sade notlar", "utilities", SampleIcon.notes.url, hue: 0.12),
                    app("Gökyüzü", "org.example.sky", "1.8", "Bu gece hangi yıldızlar var", "lifestyle", SampleArt.icon("moon.stars.fill", 0.68), hue: 0.68),
                    app("Satranç", "org.example.chess", "5.0", "Arkadaşınızla ya da tek başınıza", "games", SampleArt.icon("crown.fill", 0.05), hue: 0.05),
                ],
                subtitle: "Küçük, açık kaynaklı uygulamalar",
                sourceDescription: "Gönüllülerin geliştirdiği uygulamalar. Hepsinin kodu açık, hiçbirinde reklam yok.",
                website: URL(string: "https://ornek.example"),
                headerURL: SampleArt.header(),
                featuredBundleIdentifiers: [filmID, "org.example.sky", "org.example.chess"],
                news: [
                    NewsItem(title: "Film Rafı 2.4 çıktı", caption: "Listeler artık arkadaşlarınızla paylaşılabiliyor.",
                             date: .now.addingTimeInterval(-86_400), tintHex: "1F8A78", appBundleIdentifier: filmID),
                    NewsItem(title: "Kaynak taşınıyor", caption: "Yeni adres gelecek ay açılacak. Bir şey yapmanız gerekmez.",
                             date: .now.addingTimeInterval(-9 * 86_400), url: URL(string: "https://ornek.example/haber")),
                ]),
         Source(name: "Açık Uygulamalar", identifier: "org.example.two", sourceURL: URL(string: "https://acik.example/kaynak.json")!,
                iconURL: SampleArt.icon("leaf.fill", 0.36), tintHex: "3E9B4F",
                apps: [
                    app("Podcast Kutusu", "org.example.podcast", "3.0", "Bölümleri çevrimdışı dinleyin", "entertainment", SampleIcon.podcast.url, hue: 0.95),
                    app("Koşu Günlüğü", "org.example.run", "1.2", "Rotalar ve tempolar", "lifestyle", SampleArt.icon("figure.run", 0.55), hue: 0.55),
                ])]
    }

    private static func app(_ name: String, _ id: String, _ version: String, _ subtitle: String, _ category: String, _ icon: URL?,
                            hue: CGFloat) -> StoreApp {
        let download = URL(string: "https://ornek.example/uygulama.ipa")!
        return StoreApp(
            id: id == filmID ? filmAppID : UUID(), name: name, bundleIdentifier: id, developerName: "Örnek Geliştirici",
            localizedDescription: "\(subtitle). Hesap açmanız gerekmez, verileriniz telefonunuzda kalır ve istediğiniz zaman dışa aktarabilirsiniz.\n\nBüyük arşivlerde de hızlı çalışır. Koyu görünümü, büyük yazıyı ve VoiceOver'ı destekler. Araç takımı ve kestirmelerle ana ekrandan kullanabilirsiniz. Geri bildirimleriniz için proje sayfasına yazın.",
            iconSymbol: "app", iconURL: icon, tintHex: "5A7ADA",
            versions: [
                AppVersion(version: version, date: .now.addingTimeInterval(-2 * 86_400), downloadURL: download, sizeBytes: 86_000_000,
                           minOSVersion: "17.0", localizedDescription: "Klasörler arasında arama eklendi. Büyük notlar daha hızlı açılıyor."),
                AppVersion(version: "1.0", date: .now.addingTimeInterval(-90 * 86_400), downloadURL: download, sizeBytes: 71_000_000),
            ],
            subtitle: subtitle, category: category,
            screenshots: (0..<3).compactMap { SampleArt.screenshot(name, hue, $0).map { Screenshot(url: $0) } },
            permissions: [AppPermission(name: "Camera", detail: ""), AppPermission(name: "LocalNetwork", detail: "")])
    }
}

/// Pictures drawn into temporary files.
@MainActor
enum SampleArt {
    /// Much wider than the page.
    static func header() -> URL? {
        draw("Header", CGSize(width: 1_600, height: 400)) { context, size in
            for index in 0..<8 {
                context.cgContext.setFillColor(UIColor(hue: CGFloat(index) / 8, saturation: 0.45, brightness: 0.85, alpha: 1).cgColor)
                context.fill(CGRect(x: CGFloat(index) * size.width / 8, y: 0, width: size.width / 8, height: size.height))
            }
        }
    }

    static func icon(_ symbol: String, _ hue: CGFloat) -> URL? {
        draw("Icon-\(symbol)", CGSize(width: 216, height: 216)) { context, size in
            gradient(hue, context, size)
            let configuration = UIImage.SymbolConfiguration(pointSize: 96, weight: .medium)
            guard let image = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
            image.draw(at: CGPoint(x: (size.width - image.size.width) / 2, y: (size.height - image.size.height) / 2))
        }
    }

    static func screenshot(_ name: String, _ hue: CGFloat, _ index: Int) -> URL? {
        draw("Shot-\(name)-\(index)", CGSize(width: 390, height: 844)) { context, size in
            UIColor(hue: hue, saturation: 0.06, brightness: 1, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            (name as NSString).draw(at: CGPoint(x: 28, y: 84), withAttributes: [.font: UIFont.systemFont(ofSize: 36, weight: .bold)])
            for row in 0..<4 {
                let height = index == 1 ? 250.0 : 130.0
                UIColor(hue: hue, saturation: 0.25 + 0.15 * CGFloat(row), brightness: 0.92, alpha: 1).setFill()
                UIBezierPath(roundedRect: CGRect(x: 28, y: 156 + Double(row) * (height + 18), width: 334, height: height), cornerRadius: 26).fill()
            }
        }
    }

    private static func gradient(_ hue: CGFloat, _ context: UIGraphicsImageRendererContext, _ size: CGSize) {
        let colors = [UIColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1), UIColor(hue: hue, saturation: 0.8, brightness: 0.62, alpha: 1)]
        guard let gradient = CGGradient(colorsSpace: nil, colors: colors.map(\.cgColor) as CFArray, locations: nil) else { return }
        context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
    }

    private static func draw(_ name: String, _ size: CGSize, _ body: (UIGraphicsImageRendererContext, CGSize) -> Void) -> URL? {
        let file = FileManager.default.temporaryDirectory.appending(path: "Sample\(name).png")
        if !FileManager.default.fileExists(atPath: file.path) {
            try? UIGraphicsImageRenderer(size: size).pngData { body($0, size) }.write(to: file)
        }
        return file
    }
}
#endif
