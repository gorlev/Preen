// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import SwiftUI

/// Two made-up sources with everything a source can have.
@MainActor
enum SampleStore {
    static let address = URL(string: "https://apps.example/source.json")!
    static let filmID = "org.example.film"
    static let filmAppID = UUID()

    static var sources: [Source] {
        [Source(name: SampleText.of("Örnek Kaynak"), identifier: "org.example.one", sourceURL: address, iconURL: SampleArt.icon("shippingbox.fill", 0.63),
                tintHex: "4A5BE6",
                apps: [
                    app(SampleText.of("Film Rafı"), filmID, "2.4", SampleText.of("İzlediklerinizi tek yerde tutun"), "entertainment", SampleIcon.film.url, hue: 0.47),
                    app(SampleText.of("Not Defteri"), "org.example.notes", "3.1", SampleText.of("Hızlı ve sade notlar"), "utilities", SampleIcon.notes.url, hue: 0.12),
                    app(SampleText.of("Gökyüzü"), "org.example.sky", "1.8", SampleText.of("Bu gece hangi yıldızlar var"), "lifestyle", SampleArt.icon("moon.stars.fill", 0.68), hue: 0.68),
                    app(SampleText.of("Satranç"), "org.example.chess", "5.0", SampleText.of("Arkadaşınızla ya da tek başınıza"), "games", SampleArt.icon("crown.fill", 0.05), hue: 0.05),
                ],
                subtitle: SampleText.of("Küçük, açık kaynaklı uygulamalar"),
                sourceDescription: SampleText.of("Gönüllülerin geliştirdiği uygulamalar. Hepsinin kodu açık, hiçbirinde reklam yok."),
                website: URL(string: "https://apps.example"),
                headerURL: SampleArt.header(),
                featuredBundleIdentifiers: [filmID, "org.example.sky", "org.example.chess"],
                news: [
                    NewsItem(title: SampleText.of("Film Rafı 2.4 çıktı"), caption: SampleText.of("Listeler artık arkadaşlarınızla paylaşılabiliyor."),
                             date: .now.addingTimeInterval(-86_400), tintHex: "1F8A78", appBundleIdentifier: filmID),
                    NewsItem(title: SampleText.of("Kaynak taşınıyor"), caption: SampleText.of("Yeni adres gelecek ay açılacak. Bir şey yapmanız gerekmez."),
                             date: .now.addingTimeInterval(-9 * 86_400), url: URL(string: "https://apps.example/news")),
                ]),
         Source(name: SampleText.of("Açık Uygulamalar"), identifier: "org.example.two", sourceURL: URL(string: "https://open.example/source.json")!,
                iconURL: SampleArt.icon("leaf.fill", 0.36), tintHex: "3E9B4F",
                apps: [
                    app(SampleText.of("Podcast Kutusu"), "org.example.podcast", "3.0", SampleText.of("Bölümleri çevrimdışı dinleyin"), "entertainment", SampleIcon.podcast.url, hue: 0.95),
                    app(SampleText.of("Koşu Günlüğü"), "org.example.run", "1.2", SampleText.of("Rotalar ve tempolar"), "lifestyle", SampleArt.icon("figure.run", 0.55), hue: 0.55),
                ])]
    }

    private static func app(_ name: String, _ id: String, _ version: String, _ subtitle: String, _ category: String, _ icon: URL?,
                            hue: CGFloat) -> StoreApp {
        let download = URL(string: "https://apps.example/app.ipa")!
        return StoreApp(
            id: id == filmID ? filmAppID : UUID(), name: name, bundleIdentifier: id, developerName: SampleText.of("Örnek Geliştirici"),
            localizedDescription: "\(subtitle). " + SampleText.of("Hesap açmanız gerekmez, verileriniz telefonunuzda kalır ve istediğiniz zaman dışa aktarabilirsiniz.") + "\n\n" + SampleText.of("Büyük arşivlerde de hızlı çalışır. Koyu görünümü, büyük yazıyı ve VoiceOver'ı destekler. Araç takımı ve kestirmelerle ana ekrandan kullanabilirsiniz. Geri bildirimleriniz için proje sayfasına yazın."),
            iconSymbol: "app", iconURL: icon, tintHex: "5A7ADA",
            versions: [
                AppVersion(version: version, date: .now.addingTimeInterval(-2 * 86_400), downloadURL: download, sizeBytes: 86_000_000,
                           minOSVersion: "17.0", localizedDescription: SampleText.of("Klasörler arasında arama eklendi. Büyük notlar daha hızlı açılıyor.")),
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
            gradient(0.66, context, size)
            // Hills of light, darker towards the front.
            for (index, hue) in [0.62, 0.7, 0.78, 0.02].enumerated() {
                let top = size.height * (0.3 + 0.17 * CGFloat(index))
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: 0, through: size.width, by: 8) {
                    path.addLine(to: CGPoint(x: x, y: top + sin(x / 210 + CGFloat(index) * 1.9) * 46))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.close()
                UIColor(hue: hue, saturation: 0.6, brightness: 0.95, alpha: 0.42).setFill()
                path.fill()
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
