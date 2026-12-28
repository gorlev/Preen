// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Changes made to the app while it is signed: identity, icon, compatibility
/// switches, entitlements, injected tweaks and Info.plist keys. Opened from the
/// install sheet; edits apply to that install only.
struct AdvancedSigningOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var options: SigningOptions
    let target: InstallTarget
    let versionPlaceholder: String
    let appPlatform: AppPlatform?

    @State private var pickingIcon = false
    @State private var pickingEntitlements = false
    @State private var pickingInjections = false

    private var isTVApp: Bool { appPlatform == .tvos }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                appSection
                compatibilitySection
                entitlementsSection
                injectionSection
                plistSection
            }
            .formStyle(.grouped)

            HStack {
                Button("Tümünü Sıfırla") { options = SigningOptions() }
                    .disabled(options.isEmpty)
                Spacer()
                Button("Bitti") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 560, height: 640)
        .noInitialFocus()
        .dismissesOnEscape { dismiss() }
        .fileImporter(isPresented: $pickingIcon, allowedContentTypes: [.png, .jpeg, .heic]) { result in
            if case .success(let url) = result { options.iconURL = url }
        }
        .fileImporter(isPresented: $pickingEntitlements,
                      allowedContentTypes: [.propertyList, .xml, .entitlementsType]) { result in
            if case .success(let url) = result { options.entitlementsURL = url }
        }
        .fileImporter(isPresented: $pickingInjections,
                      allowedContentTypes: [.dylibType, .debType, .framework, .bundle],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                options.injections.append(contentsOf: urls.filter { !options.injections.contains($0) })
            }
        }
    }

    // MARK: Sections

    private var appSection: some View {
        Section {
            TextField("Uygulama adı", text: $options.displayName, prompt: Text(target.name))
            TextField("Bundle ID", text: $options.bundleIdentifier, prompt: Text(target.bundleIdentifier))
            TextField("Sürüm", text: $options.bundleVersion, prompt: Text(verbatim: versionPlaceholder))
            LabeledContent("Simge") {
                HStack(spacing: 8) {
                    if let url = options.iconURL, let image = NSImage(contentsOf: url) {
                        Image(nsImage: image)
                            .resizable()
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .accessibilityLabel(Text(verbatim: url.lastPathComponent))
                        Button("Kaldır") { options.iconURL = nil }
                    }
                    Button("Seç…") { pickingIcon = true }
                }
            }
            .disabled(isTVApp)
        } header: {
            Text("Uygulama")
        } footer: {
            Text(isTVApp
                 ? "Boş alanlar özgün değeri korur. tvOS uygulamalarının simgesi değiştirilemez."
                 : "Boş alanlar özgün değeri korur. Profilin App ID'si wildcard değilse (ör. com.adiniz.uygulama), bundle ID'yi bu ID ile aynı yapın; aksi halde kurulum reddedilir.")
        }
    }

    private var compatibilitySection: some View {
        Section("Uyumluluk") {
            Toggle(isOn: $options.supportOlderOS) {
                Text("Eski sistem sürümlerine izin ver")
                Text("En düşük sistem sürümünü \(SigningOptions.olderOSVersion) yapar. Uygulama, desteklemediği sürümlerde yine de çökebilir.")
            }
            Toggle(isOn: $options.removeDeviceLimits) {
                Text("Cihaz kısıtlamalarını kaldır")
                Text("Yalnızca iPhone ya da yalnızca iPad için yayımlanan uygulamaların her ikisine de kurulmasına izin verir.")
            }
            .disabled(isTVApp)
            Toggle(isOn: $options.enableFileSharing) {
                Text("Dosya paylaşımını aç")
                Text("Uygulamanın Belgeler klasörü Finder'da ve Dosyalar uygulamasında görünür.")
            }
            Toggle(isOn: $options.removeExtensions) {
                Text("Uzantıları ve Watch uygulamasını kaldır")
                Text("Widget'lar ve diğer uzantılar çalışmaz; ücretsiz hesapta daha az App ID gerekir ve uzantı imzalama hataları ortadan kalkar.")
            }
        }
    }

    private var entitlementsSection: some View {
        Section {
            LabeledContent("Entitlements dosyası") {
                HStack(spacing: 8) {
                    if let url = options.entitlementsURL {
                        Label(url.lastPathComponent, systemImage: "doc")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(url.lastPathComponent)
                        Button("Kaldır") { options.entitlementsURL = nil }
                    } else {
                        Text("Profilden").foregroundStyle(.secondary)
                    }
                    Button("Seç…") { pickingEntitlements = true }
                }
            }
        } header: {
            Text("Entitlements")
        } footer: {
            Text("Seçilen .plist, profilin entitlements'ı yerine kullanılır. Profilin izin vermediği yetkiler kurulumu başarısız kılar.")
        }
    }

    private var injectionSection: some View {
        Section {
            ForEach(options.injections, id: \.self) { url in
                HStack {
                    Label(url.lastPathComponent, systemImage: symbol(for: url))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(url.lastPathComponent)
                    Spacer()
                    Button {
                        options.injections.removeAll { $0 == url }
                    } label: {
                        Label("Kaldır", systemImage: "minus.circle")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Listeden çıkar")
                    .accessibilityLabel(Text("“\(url.lastPathComponent)” öğesini listeden çıkar"))
                }
            }
            Button("Ekle…") { pickingInjections = true }
            Toggle(isOn: $options.weakInject) {
                Text("Zayıf bağla")
                Text("Eklenen dosya cihazda bulunamazsa uygulama çökmez, onu atlar.")
            }
            .disabled(options.injections.isEmpty)
        } header: {
            Text("Enjeksiyon")
        } footer: {
            Text(".dylib, .framework, .bundle veya .deb ekleyebilirsiniz. .deb paketlerindeki dylib, framework ve bundle'lar çıkarılıp eklenir. Tweak'lerin çoğunun ihtiyaç duyduğu kancalama kütüphanesini (ElleKit) Preen iOS uygulamalarına kendisi ekler; iOS 15 veya sonrası gerekir.")
        }
    }

    private var plistSection: some View {
        Section {
            ForEach($options.plistOverrides) { $item in
                HStack(spacing: 8) {
                    TextField("Anahtar", text: $item.key, prompt: Text(verbatim: "UIStatusBarHidden"))
                        .labelsHidden()
                    Picker("Tür", selection: $item.kind) {
                        Text("Metin").tag(InfoPlistOverride.Kind.string)
                        Text("Evet/Hayır").tag(InfoPlistOverride.Kind.boolean)
                        Text("Sayı").tag(InfoPlistOverride.Kind.number)
                        Text("Sil").tag(InfoPlistOverride.Kind.remove)
                    }
                    .labelsHidden()
                    .fixedSize()
                    if item.kind != .remove {
                        TextField("Değer", text: $item.value,
                                  prompt: Text(item.kind == .boolean ? "evet / hayır" : item.kind == .number ? "0" : ""))
                            .labelsHidden()
                    }
                    // Shown only by color otherwise: a key whose value does not
                    // fit its type is skipped while signing.
                    if !item.key.isEmpty && !item.isValid {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help("Değer bu türe uymuyor; bu anahtar uygulanmaz.")
                            .accessibilityLabel(Text("Değer bu türe uymuyor; bu anahtar uygulanmaz."))
                    }
                    Button {
                        options.plistOverrides.removeAll { $0.id == item.id }
                    } label: {
                        Label("Kaldır", systemImage: "minus.circle")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Bu değişikliği çıkar")
                }
                .foregroundStyle(item.key.isEmpty || item.isValid ? Color.primary : Color.orange)
            }
            Button("Anahtar Ekle") { options.plistOverrides.append(InfoPlistOverride()) }
        } header: {
            Text("Info.plist")
        } footer: {
            Text("Bu anahtarlar yukarıdaki seçeneklerden sonra uygulanır, yani onların yerine geçer.")
        }
    }

    private func symbol(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "deb": return "shippingbox"
        case "framework": return "building.columns"
        case "bundle": return "folder"
        default: return "puzzlepiece.extension"
        }
    }
}

extension UTType {
    static let debType = UTType(filenameExtension: "deb") ?? .data
    static let entitlementsType = UTType(filenameExtension: "entitlements") ?? .propertyList
}
