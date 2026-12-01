// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The signing guide opens in its own window so it can stay next to Xcode or
/// Keychain Access while the user follows the steps.
enum GuideWindow {
    static let id = "signing-guide"
}

/// How to get the .p12 and .mobileprovision Preen needs, for free and paid
/// Apple accounts.
struct SigningGuideView: View {
    private enum Route: Hashable { case xcode, portal }

    @State private var route: Route = .xcode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                GuideSection(title: "En kolay yol: Apple ID") {
                    Text("Developer hesabınız yoksa dosya hazırlamanız gerekmez. İmzalama sayfasında **Apple ID ile Giriş Yap**'ı seçin; Preen cihazı kaydeder, sertifikayı ve profili oluşturur ve ücretsiz hesabın 7 günlük imzasını süresi dolmadan yeniler. Aşağıdaki adımlar yalnızca kendi .p12 ve .mobileprovision dosyalarınızı kullanmak istiyorsanız gerekir.")
                }

                GuideSection(title: "Neye ihtiyacınız var?") {
                    Text("Preen iki dosyayla imzalar: sertifikanızı ve özel anahtarınızı içeren bir **.p12** dosyası ve bu sertifikayla oluşturulmuş, kuracağınız cihazların UDID'lerini içeren bir **.mobileprovision** profili. iPhone ve iPad için iOS profili, Apple TV için tvOS profili gerekir; biri diğerinin yerine geçmez.")
                    AccountComparison()
                }

                Picker("Yöntem", selection: $route) {
                    Text("Xcode ile (ücretsiz veya ücretli)").tag(Route.xcode)
                    Text("Developer portalı ile (ücretli)").tag(Route.portal)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch route {
                case .xcode: xcodeRoute
                case .portal: portalRoute
                }

                GuideSection(title: "Cihazın UDID'sini bulmak") {
                    StepRow(number: 1, text: "Cihazı Mac'e bağlayın; Preen'de Cihazlar'da cihazı seçin ve UDID'nin yanındaki kopyala düğmesine tıklayın.")
                    StepRow(number: 2, text: "Ya da Finder'da cihazı seçin, adının altındaki bilgi satırına UDID görünene kadar tıklayın, sonra sağ tıklayıp “UDID'yi Kopyala”yı seçin.")
                    Note("Profili oluşturduktan sonra yeni bir cihaz eklerseniz profili yeniden oluşturup Preen'e tekrar içe aktarmanız gerekir.")
                }

                GuideSection(title: "İlk kurulumdan önce") {
                    StepRow(number: 1, text: "iPhone veya iPad'de Ayarlar › Gizlilik ve Güvenlik › Geliştirici Modu'nu açın, cihazı yeniden başlatın ve sorulduğunda Aç'a dokunun. Bu seçenek cihaz bir Mac'e bağlandıktan sonra görünür. Apple TV'de gerekmez.")
                    StepRow(number: 2, text: "Preen'de Sertifikalar › Sertifika İçe Aktar ile .p12 dosyasını, parolasını ve .mobileprovision profilini ekleyin.")
                    StepRow(number: 3, text: "Bir kaynaktan uygulama seçin ya da bir .ipa içe aktarın, sonra İmzala ve Kur'a tıklayın.")
                }

                GuideSection(title: "JIT ile açmak") {
                    Text("Emülatörler ve sanal makineler (UTM, Dolphin gibi) hızlı çalışmak için JIT'e ihtiyaç duyar. Uygulamayı kurarken **Kurduktan sonra JIT ile aç**'ı seçin ya da kurulu uygulamayı Kütüphane'deki uygulama sayfasından veya Cihazlar'daki listeden **JIT ile Aç** ile açın.")
                    Bullet("JIT yalnızca Apple ID ile veya geliştirme profili olan bir sertifikayla imzalanan uygulamalarda çalışır.")
                    Bullet("JIT yalnızca o açılış için geçerlidir; uygulamayı ana ekrandan açarsanız JIT olmaz.")
                    Bullet("Cihaz bağlı ve kilidi açık olmalı; Geliştirici Modu açık olmalı.")
                }

                GuideSection(title: "Kurulum başarısız olursa") {
                    Bullet("**Cihaz profilde yok:** cihazın UDID'sini kaydedin, profili yeniden oluşturun ve tekrar içe aktarın.")
                    Bullet("**Bundle ID eşleşmiyor:** profilin App ID'si wildcard değilse, kurulum penceresinde Gelişmiş Seçenekler › Bundle identifier'ı App ID ile aynı yapın.")
                    Bullet("**Yetki (entitlement) hatası:** uygulama App Groups gibi profilin vermediği bir yetki istiyor olabilir; bu yetkiyi App ID'de etkinleştirip profili yenileyin.")
                    Bullet("**Platform uyuşmuyor:** iOS uygulaması Apple TV'ye, tvOS uygulaması iPhone'a kurulamaz.")
                    Bullet("**Süresi dolan profil:** ücretsiz hesapta profil 7 günde dolar; yeni profil alıp uygulamayı yeniden imzalayın.")
                }
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("İmzalama Rehberi")
        .noInitialFocus()
    }

    @ViewBuilder private var xcodeRoute: some View {
        GuideSection(title: "1. Sertifikayı Xcode'da oluşturun") {
            StepRow(number: 1, text: "Xcode › Ayarlar › Hesaplar'da Apple ID'nizi ekleyin. Ücretsiz hesaplar “Personal Team” olarak görünür.")
            StepRow(number: 2, text: "Takımı seçip “Manage Certificates…”e tıklayın, + düğmesinden **Apple Development**'ı seçin.")
            StepRow(number: 3, text: "Listede sertifikaya sağ tıklayıp **Export Certificate**'ı seçin, bir parola belirleyin ve .p12 dosyasını kaydedin.")
        }
        GuideSection(title: "2. Profili alın") {
            StepRow(number: 1, text: "Cihazı Mac'e bağlayın. Xcode'da yeni bir iOS (Apple TV için tvOS) uygulama projesi oluşturun ve Signing & Capabilities'te takımınızı seçin.")
            StepRow(number: 2, text: "Projeyi bir kez cihazda çalıştırın. Xcode cihazı kaydeder ve bir geliştirme profili oluşturur.")
            StepRow(number: 3, text: "Profil dosyasını ~/Library/Developer/Xcode/UserData/Provisioning Profiles klasöründe bulun (eski Xcode sürümlerinde ~/Library/MobileDevice/Provisioning Profiles). Finder'da Git › Klasöre Git ile açabilirsiniz.")
            Note("Bu profil yalnızca projenizdeki bundle ID için geçerlidir. Preen'de kurarken Gelişmiş Seçenekler › Bundle identifier'ı aynı ID yapın. Ücretsiz hesapta profil 7 gün geçerlidir.")
        }
    }

    @ViewBuilder private var portalRoute: some View {
        GuideSection(title: "1. Sertifika oluşturun") {
            StepRow(number: 1, text: "Anahtar Zinciri Erişimi'ni açın (Spotlight'ta arayın). Menüden Anahtar Zinciri Erişimi › Sertifika Yardımcısı › Bir Sertifika Otoritesinden Sertifika İste'yi seçin.")
            StepRow(number: 2, text: "E-postanızı ve bir ad girin, “Diske kaydedildi”yi seçip .certSigningRequest dosyasını kaydedin. Bu işlem Mac'inizde bir özel anahtar oluşturur; silmeyin.")
            StepRow(number: 3, text: "developer.apple.com/account › Certificates › + ile **Apple Development** ya da **Apple Distribution** seçin, CSR dosyasını yükleyin ve .cer dosyasını indirin.")
            StepRow(number: 4, text: ".cer dosyasına çift tıklayın; sertifika, özel anahtarıyla birlikte Anahtar Zinciri'nde login › Sertifikalarım altına eklenir.")
        }
        GuideSection(title: "2. Cihazları ve App ID'yi kaydedin") {
            StepRow(number: 1, text: "Devices › + ile kuracağınız her iPhone, iPad ve Apple TV'yi adı ve UDID'siyle ekleyin.")
            StepRow(number: 2, text: "Identifiers › + › App IDs › App ile bir App ID oluşturun. Birçok uygulamayı tek profille imzalamak için **wildcard** (ör. com.adiniz.*) seçin.")
            Note("Wildcard App ID'ler App Groups ve Push Notifications gibi yetkileri taşıyamaz. Çoğu uygulama bunlar olmadan çalışır; gerekiyorsa uygulamaya özel (explicit) bir App ID oluşturun.")
        }
        GuideSection(title: "3. Profil oluşturun") {
            StepRow(number: 1, text: "Profiles › + ile sertifikanıza uygun türü seçin: Apple Development için **iOS App Development** veya **tvOS App Development**, Apple Distribution için **Ad Hoc** veya **tvOS Ad Hoc**.")
            StepRow(number: 2, text: "App ID'yi, sertifikanızı ve kuracağınız cihazları seçin, profile bir ad verip .mobileprovision dosyasını indirin.")
        }
        GuideSection(title: "4. .p12 dosyasını dışa aktarın") {
            StepRow(number: 1, text: "Anahtar Zinciri Erişimi'nde login › Sertifikalarım'da sertifikanızı bulun; açınca altında özel anahtarın göründüğünü doğrulayın.")
            StepRow(number: 2, text: "Sertifikaya sağ tıklayıp Dışa Aktar'ı seçin, biçim olarak .p12 (Personal Information Exchange) seçin ve bir parola belirleyin.")
        }
    }
}

/// Free versus paid Apple accounts, as a small table.
private struct AccountComparison: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text(verbatim: "")
                Text("Ücretsiz Apple ID").fontWeight(.semibold)
                Text("Apple Developer Program").fontWeight(.semibold)
            }
            Divider().gridCellColumns(3)
            GridRow {
                Text("Profil süresi").foregroundStyle(.secondary)
                Text("7 gün")
                Text("1 yıl")
            }
            GridRow {
                Text("Uygulama sınırı").foregroundStyle(.secondary)
                Text("Cihaz başına 3 uygulama, haftada 10 App ID")
                Text("Cihaz türü başına yılda 100 cihaz")
            }
            GridRow {
                Text("Developer portalı").foregroundStyle(.secondary)
                Text("Yok; profil Xcode'dan gelir")
                Text("Var; wildcard ve Ad Hoc profiller")
            }
        }
        .font(.callout)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct GuideSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3).fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Bullet: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "•").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Note: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .font(.callout)
    }
}
