// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A step-by-step guide, shown in a sheet, explaining how to obtain the .p12 and
/// .mobileprovision needed to sign apps. Strings are localizable.
struct SigningGuideView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text("Sertifika Nasıl Oluşturulur?").font(.headline)
                    Text(".p12 ve .mobileprovision dosyalarını hazırlama rehberi")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    calloutBox

                    GuideStep(number: 1, title: "Gereksinimler", items: [
                        "Apple Developer Program üyeliği olan bir Apple ID (yıllık $99).",
                        "Bir Mac (Anahtar Zinciri Erişimi / Keychain Access).",
                        "Profile eklemek istediğin cihazların UDID'leri."
                    ])

                    GuideStep(number: 2, title: "Sertifika İmza İsteği (CSR) oluştur", items: [
                        "Anahtar Zinciri Erişimi'ni aç.",
                        "Menü: Anahtar Zinciri Erişimi → Sertifika Yardımcısı → Bir Sertifika Yetkilisinden Sertifika İste.",
                        "E-posta ve Ortak Ad'ı (ör. \"My Distribution Key\") gir, \"Diske kaydedildi\"yi seç, devam et ve .certSigningRequest dosyasını kaydet.",
                        "Bu, login anahtar zincirinde bir özel anahtar oluşturur — silme, imzalama için gerekli."
                    ])

                    GuideStep(number: 3, title: "Distribution sertifikası oluştur", items: [
                        "developer.apple.com/account → Certificates, IDs & Profiles → Certificates.",
                        "+ → \"Apple Distribution\" seç.",
                        "Kaydettiğin .certSigningRequest dosyasını yükle, devam et ve .cer dosyasını indir.",
                        ".cer'e çift tıkla; Anahtar Zinciri → login → Sertifikalarım altında \"Apple Distribution: ADIN (TEAM_ID)\" olarak eklenir. (CSR'ı oluşturduğun Mac'te yap.)"
                    ])

                    GuideStep(number: 4, title: "Cihazları kaydet", items: [
                        "Developer portalında Devices bölümüne git.",
                        "Uygulamayı kuracağın her cihaz için ad + UDID ekle.",
                        "tvOS için: Apple TV'nin UDID'sini de buraya ekle."
                    ])

                    GuideStep(number: 5, title: "App ID oluştur", items: [
                        "Identifiers → + → \"App IDs\" → App seç.",
                        "Bir açıklama ve bir Bundle ID belirle (ör. com.senindomainin.app). Wildcard (*) kullanma.",
                        "Gerekli capability'leri (ör. Push Notifications, App Groups) etkinleştir.",
                        "Register'a tıkla."
                    ])

                    GuideStep(number: 6, title: "Ad Hoc provizyon profili oluştur", items: [
                        "Profiles → +.",
                        "Distribution altında \"Ad Hoc\" seç, devam et.",
                        "Oluşturduğun App ID'yi ve Distribution sertifikasını seç.",
                        "Kurulum yapılacak cihazları seç (tvOS için Apple TV'yi işaretle).",
                        "Profile bir ad ver, oluştur ve .mobileprovision dosyasını indir."
                    ], highlight: "tvOS için bir Apple TV'ye kuracaksan, profili oluştururken Apple TV cihazını da seçtiğinden ve profilin tvOS platformu için olduğundan emin ol.")

                    GuideStep(number: 7, title: ".p12 dışa aktar (sertifika + özel anahtar)", items: [
                        "Anahtar Zinciri → login → Sertifikalarım.",
                        "Apple Distribution sertifikanı bul; altında özel anahtarın göründüğünü doğrula.",
                        "Sertifikaya (özel anahtara değil) sağ tık → Dışa Aktar.",
                        "Biçim olarak \"Personal Information Exchange (.p12)\" seç, kaydet.",
                        ".p12'yi korumak için bir parola belirle. Bu parolayı Preen'de içe aktarırken kullanacaksın."
                    ])

                    GuideStep(number: 8, title: "Preen'de kullan", items: [
                        "Sertifikalar sekmesinde \"İçe Aktar\" ile .p12 (+ parola) ve .mobileprovision dosyalarını ekle.",
                        "Ardından bir kaynaktan ya da elle IPA seçip imzala & kur."
                    ])
                }
                .padding(20)
            }
        }
        .frame(width: 560, height: 640)
    }

    private var calloutBox: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
            Text("Apple TV'ye kurulum için bir **tvOS Ad Hoc** profili gerekir ve profilde Apple TV'nin UDID'si bulunmalıdır. iOS profili tvOS'ta çalışmaz.")
                .font(.callout)
        }
        .padding(12)
        .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct GuideStep: View {
    let number: Int
    let title: LocalizedStringKey
    let items: [LocalizedStringKey]
    var highlight: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(number)")
                    .font(.callout).fontWeight(.bold).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor, in: Circle())
                Text(title).font(.headline)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "circle.fill").font(.system(size: 4)).foregroundStyle(.secondary)
                            .padding(.top, 7)
                        Text(item).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.leading, 30)
            if let highlight {
                Label(highlight, systemImage: "exclamationmark.circle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .padding(.leading, 30)
            }
        }
    }
}
