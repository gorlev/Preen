// SPDX-License-Identifier: GPL-3.0-or-later
import PhotosUI
import SwiftUI

/// Opens the options from the install sheet and says how many are changed.
struct OptionsRow: View {
    let app: IncomingApp
    @Environment(PhoneModel.self) private var model
    #if DEBUG
    @State private var isOpen = [.options, .tvoptions].contains(SampleScreen.requested)
    #else
    @State private var isOpen = false
    #endif

    var body: some View {
        let count = app.options.phoneChangeCount
        let value = count == 0 ? "" : String(localized: "\(count) değişiklik")
        Button { isOpen = true } label: {
            HStack(spacing: 8) {
                FactRow(title: "Gelişmiş Seçenekler", value: value)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.muted)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(model.isBusy)
        .accessibilityLabel(Text("Gelişmiş Seçenekler"))
        .accessibilityValue(Text(verbatim: value))
        .sheet(isPresented: $isOpen) {
            OptionsPage(app: app) { isOpen = false }.environment(model)
        }
    }
}

/// Changes made to an app while it is signed. They apply at once, and later
/// versions keep them.
struct OptionsPage: View {
    let app: IncomingApp
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var problem: PhoneProblem?
    @State private var isReading = false
    @State private var picksPhoto = false
    @State private var picksFile = false
    @State private var photo: PhotosPickerItem?

    /// Photos of today's phones stay below it.
    private static let largestPicture = 100 << 20

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        if !app.isForAppleTV { icon }
                        OptionField(title: "Uygulama adı", original: app.name, text: text(\.displayName))
                        OptionField(title: "Sürüm", original: app.version, text: text(\.bundleVersion))
                            .keyboardType(.numbersAndPunctuation)
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            if let problem { Text(problem.message).foregroundStyle(Color.warn) }
                            Text("Boş alanlar özgün değeri korur. Değiştirdiğiniz sürüm numarası yalnızca bu sürüm içindir.")
                                .foregroundStyle(Color.muted)
                        }
                    }
                    Section {
                        OptionSwitch(title: "Eski sistem sürümlerine izin ver",
                                     help: "En düşük sistem sürümünü \(app.isForAppleTV ? "9.0" : SigningOptions.olderOSVersion) yapar. Uygulama, desteklemediği sürümlerde yine de çökebilir.",
                                     isOn: isOn(\.supportOlderOS))
                        if app.isForAppleTV {
                            OptionSwitch(title: "Uzantıları kaldır",
                                         help: "Uygulama Ana Ekran'ın üstündeki Top Shelf'te bir şey göstermez, diğer uzantıları da çalışmaz. Uzantı imzalama hataları ortadan kalkar.",
                                         isOn: isOn(\.removeExtensions))
                        } else {
                            OptionSwitch(title: "Cihaz kısıtlamalarını kaldır",
                                         help: "Yalnızca iPhone ya da yalnızca iPad için yayımlanan uygulamaların her ikisine de kurulmasına izin verir.",
                                         isOn: isOn(\.removeDeviceLimits))
                            OptionSwitch(title: "Dosya paylaşımını aç",
                                         help: "Uygulamanın Belgeler klasörü Finder'da ve Dosyalar uygulamasında görünür.",
                                         isOn: isOn(\.enableFileSharing))
                            OptionSwitch(title: "Uzantıları ve Watch uygulamasını kaldır",
                                         help: "Widget'lar ve diğer uzantılar çalışmaz; ücretsiz hesapta daha az App ID gerekir ve uzantı imzalama hataları ortadan kalkar.",
                                         isOn: isOn(\.removeExtensions))
                        }
                    } header: {
                        Text("Uyumluluk").foregroundStyle(Color.muted)
                    }
                    if !app.isForAppleTV, model.offersNotifications(for: model.incoming ?? app) {
                        Section {
                            OptionSwitch(title: "Bildirimler için imzala",
                                         help: "Anlık bildirimler dağıtım sertifikası ister; hesabınızda yoksa Preen bir tane oluşturur. Uygulama kendi bundle ID'siyle kurulur, bu yüzden App Store sürümüyle yan yana duramaz. Bazı uygulamalar yine de bildirim alamaz.",
                                         isOn: isOn(\.signsForNotifications))
                        } header: {
                            Text("Bildirimler").foregroundStyle(Color.muted)
                        }
                    }
                    if app.options.phoneChangeCount > 0 {
                        Section {
                            Button("Tümünü Sıfırla") {
                                problem = nil
                                model.changeOptions { $0 = $0.takingPhoneOptions(from: .none) }
                            }
                            .frame(minHeight: 28)
                        }
                    }
                }
                .listRowBackground(Color.fill)
            }
            .quietGroups()
            .contentMargins(.top, 8, for: .scrollContent)
            // The sheet behind it centers its text.
            .multilineTextAlignment(.leading)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Gelişmiş Seçenekler")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Bitti", action: close) }
            }
        }
        .photosPicker(isPresented: $picksPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, new in
            guard let new else { return }
            photo = nil
            take {
                guard let data = try? await new.loadTransferable(type: Data.self) else { throw PhoneProblem(.pictureUnreadable) }
                return data
            }
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.png, .jpeg, .heic]) { result in
            guard case .success(let file) = result else { return }
            take { try await Task.detached { try PickedFile.read(file, limit: Self.largestPicture).data }.value }
        }
    }

    // MARK: Icon

    private var icon: some View {
        Menu {
            Button("Fotoğraflar'dan Seç", systemImage: "photo.on.rectangle") { picksPhoto = true }
            Button("Dosyalar'dan Seç", systemImage: "folder") { picksFile = true }
            if app.options.iconID != nil {
                Button("Özgün Simgeye Dön", systemImage: "arrow.uturn.backward") {
                    problem = nil
                    model.changeOptions { ($0.iconID, $0.iconURL) = (nil, nil) }
                }
            }
        } label: {
            HStack(spacing: 14) {
                AppIcon(incoming: app, model: model, size: 60)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
                layout {
                    Text("Simge").foregroundStyle(Color.primary).frame(maxWidth: .infinity, alignment: .leading)
                    if isReading { ProgressView() } else { Text("Değiştir") }
                }
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .disabled(isReading)
        .accessibilityLabel(Text("Simge"))
        .accessibilityValue(app.options.iconID == nil ? Text("Özgün") : Text("Değiştirildi"))
    }

    private func take(_ read: @escaping () async throws -> Data) {
        (problem, isReading) = (nil, true)
        Task {
            do { try await model.chooseIcon(from: try await read()) } catch { problem = .from(error) }
            isReading = false
        }
    }

    // MARK: Values

    /// Straight from the model. `app` is as old as the last update of the sheet
    /// behind this page, and a text field would take back what was just typed.
    private var current: SigningOptions { (model.incoming ?? app).options }

    private func text(_ path: WritableKeyPath<SigningOptions, String>) -> Binding<String> {
        Binding(get: { current[keyPath: path] }, set: { new in model.changeOptions { $0[keyPath: path] = new } })
    }

    private func isOn(_ path: WritableKeyPath<SigningOptions, Bool>) -> Binding<Bool> {
        Binding(get: { current[keyPath: path] }, set: { new in model.changeOptions { $0[keyPath: path] = new } })
    }
}

/// A title with a text field at its end, or below it in very large text. The
/// original value stands in the empty field.
private struct OptionField: View {
    let title: LocalizedStringKey
    let original: String
    @Binding var text: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 16))
        layout {
            Text(title).accessibilityHidden(true)
            TextField(title, text: $text, prompt: Text(verbatim: original).foregroundStyle(Color.muted))
                // With a prompt the title is not read out.
                .accessibilityLabel(Text(title))
                .multilineTextAlignment(isLarge ? .leading : .trailing)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .frame(minHeight: 28)
        }
    }
}

private struct OptionSwitch: View {
    let title: LocalizedStringKey
    let help: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(help).font(.footnote).foregroundStyle(Color.muted)
            }
        }
        .tint(.accentColor)
    }
}
