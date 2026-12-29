// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Preen on this iPhone or iPad, for the device page: one button to install it, then
/// its state and when it was last synced.
struct PhoneClientSection: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    let device: Device
    @State private var offer: PhoneClient.Offer?
    @State private var certificates: [SigningCertificate] = []
    @State private var confirmsCertificates = false

    private var status: PhoneClient.SyncStatus { model.phoneSync[device.udid] ?? .init() }

    /// The job that is installing or renewing Preen here.
    private var activeJob: InstallJob? {
        model.phoneClientJob(on: device).flatMap { $0.isFinished ? nil : $0 }
    }

    /// Why the last install failed.
    private var installProblem: String? {
        model.phoneClientJob(on: device).flatMap { $0.stage == .failed ? $0.message : nil }
    }

    var body: some View {
        Section {
            if let activeJob {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: activeJob.progress)
                        .accessibilityLabel(Text("Preen kuruluyor"))
                    Text(activeJob.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let record = model.phoneClient(on: device) {
                installed(record)
            } else {
                LabeledContent {
                    Button(device.kind.naming("Preen'i iPhone'a Kur…")) { router.present(.phoneClient(device)) }
                } label: {
                    Text(device.kind.naming("Uygulamalarınızı Wi-Fi ağında, Mac olmadan doğrudan iPhone'dan yenileyin."))
                }
            }
            if activeJob == nil, let problem = installProblem ?? status.problem {
                Label(device.kind.naming(plain: problem), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(device.kind.naming("iPhone'da Preen"))
        } footer: {
            if activeJob == nil, model.phoneClient(on: device) != nil {
                if status.hasAnswered {
                    Text(device.kind.naming("Preen'in süresi dolmadan iPhone'da açıp uygulamaları yenileyin. Bunun için iPhone bir Wi-Fi ağına bağlı olmalı."))
                } else {
                    Text(device.kind.naming("iPhone'da Preen'i bir kez açın. Açılmıyorsa iPhone'da Geliştirici Modu'nu açın ve Ayarlar › Genel › VPN ve Aygıt Yönetimi bölümünde geliştiriciye güvenin."))
                }
            }
        }
        // Looks again after an install.
        .task(id: activeJob == nil ? model.phoneClient(on: device) : nil) {
            guard activeJob == nil, let record = model.phoneClient(on: device) else { return }
            offer = SnapshotMode.isActive ? .update : await model.phoneClientOffer(for: record)
        }
        .task(id: model.certificates) { certificates = model.phoneCertificates(for: device) }
        .confirmationDialog(device.kind.naming("Sertifikalarınız iPhone'a gönderilsin mi?"), isPresented: $confirmsCertificates) {
            Button("Gönder") { Task { await model.sendCertificates(certificates, to: device) } }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            CertificateWarning(certificates: certificates, kind: device.kind)
        }
    }

    @ViewBuilder private func installed(_ record: InstallRecord) -> some View {
        LabeledContent("Durum") {
            HStack {
                Text(statusText(record))
                    .foregroundStyle(record.isExpired ? Color.red : Color.secondary)
                if let offer {
                    Button(offer == .update ? "Güncelle…" : "Yeniden Kur…") { router.present(.phoneClient(device)) }
                }
            }
        }
        LabeledContent("Son eşitleme") {
            HStack {
                if status.isRunning {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text(device.kind.naming("iPhone eşitleniyor…")))
                } else if let date = status.mark?.date {
                    Text(date.formatted(.relative(presentation: .named)))
                } else {
                    Text("Henüz eşitlenmedi")
                }
                Button("Yeniden Eşitle") { Task { await model.syncPhone(device, isManual: true) } }
                    .disabled(status.isRunning || model.activeJobCount > 0)
                    .help(device.kind.naming("Hesabı ve kurulum kayıtlarını iPhone'a yeniden aktar"))
            }
        }
        // An older Preen there would not understand them; its update offers it.
        if !certificates.isEmpty, (offer != nil && offer != .update) || SnapshotMode.isActive {
            LabeledContent("Sertifikalarınız") {
                HStack {
                    if status.certificates != nil {
                        Text(device.kind.naming("iPhone'da Preen açılınca eklenecek"))
                    } else if Set(certificates.map(\.id)).isSubset(of: status.sentCertificates) {
                        Text("Gönderildi")
                    }
                    Button("Gönder…") { confirmsCertificates = true }
                        .disabled(status.isRunning || model.activeJobCount > 0)
                }
            }
        }
    }

    private func statusText(_ record: InstallRecord) -> String {
        guard let expiry = record.expiresAt else { return String(localized: "Kurulu") }
        return record.isExpired ? String(localized: "Süresi doldu")
            : String(localized: "Süresi \(expiry.formatted(.relative(presentation: .named))) doluyor")
    }
}

/// What sending certificates means.
private struct CertificateWarning: View {
    let certificates: [SigningCertificate]
    let kind: Device.Kind

    var body: some View {
        Text(kind.naming("Özel anahtarlar ve parolalar da kopyalanır: \(certificates.map(\.name).formatted(.list(type: .and))). Yalnızca kendi iPhone'unuza gönderin."))
    }
}

/// Says what Preen on the iPhone can and cannot do before installing it, or
/// that an update keeps everything.
struct PhoneClientSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let device: Device
    @State private var isPreparing = false
    @State private var problem: String?
    @State private var showsAppleSignIn = false
    @State private var certificates: [SigningCertificate] = []
    @State private var sendsCertificates = false
    @State private var offer: PhoneClient.Offer?
    @State private var needsCable = false

    private var installed: InstallRecord? { model.phoneClient(on: device) }

    private var hasNoPlace: Bool { model.hasNoPlaceForPhoneClient(on: device) }

    private var canInstall: Bool {
        model.isSignedInWithAppleID && !hasNoPlace && !needsCable && !isPreparing
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if needsCable {
                    Section {
                        Label {
                            Text(device.kind.naming("iPhone'u bir kez kabloyla bağlayın"))
                            Text(device.kind.naming("iPhone bu Mac'e henüz güvenmiyor. Kilidini açıp kabloyu takın ve “Bu bilgisayara güvenilsin mi?” sorulunca Güven'e dokunun. Sonrasında kabloya gerek kalmaz."))
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "cable.connector")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                        }
                    }
                }

                if installed != nil {
                    Section {
                        fact("arrow.triangle.2.circlepath", offer == .reinstallPublished
                            ? "iPhone'daki Preen bu Mac'tekinden daha yeni. Yayımlanan son sürüm indirilip yeniden kurulur. Ayarlarınız ve uygulama listeniz yerinde kalır."
                            : "iPhone'daki Preen'in yerine bu Mac'teki kopya kurulur. Ayarlarınız ve uygulama listeniz yerinde kalır.")
                        fact("calendar", "Preen'in süresi de baştan başlar.")
                    } header: {
                        Text(offer == .update ? device.kind.naming("iPhone'daki Preen'i Güncelle") : String(localized: "Preen'i Yeniden Kur"))
                    }
                } else {
                    introduction
                }

                if !certificates.isEmpty {
                    Section {
                        Toggle(isOn: $sendsCertificates) {
                            Text("Sertifikalarımı da gönder")
                            if sendsCertificates {
                                CertificateWarning(certificates: certificates, kind: device.kind)
                            } else {
                                Text(device.kind.naming("iPhone'da yeniden eklemeniz gerekmez."))
                            }
                        }
                    }
                }

                if !model.isSignedInWithAppleID {
                    Section {
                        LabeledContent("Kurmak için Apple ID ile giriş yapın.") {
                            Button("Apple ID ile Giriş Yap…") { showsAppleSignIn = true }
                        }
                    }
                } else if hasNoPlace {
                    Section {
                        Label(device.kind.naming("Bu iPhone'da ücretsiz hesabın üç yeri de dolu. Önce cihaz sayfasından bir uygulamayı kaldırın."),
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let problem {
                    Section {
                        Label(device.kind.naming(plain: problem), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                if isPreparing {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text("Preen hazırlanıyor…"))
                }
                Spacer()
                Button("Vazgeç", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(installed == nil ? "Kur" : offer == .update ? "Güncelle" : "Yeniden Kur") { install() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canInstall)
            }
            .padding(20)
        }
        .frame(width: 520)
        .noInitialFocus()
        .task {
            certificates = model.phoneCertificates(for: device)
            guard let installed else { return }
            offer = SnapshotMode.isActive ? .update : await model.phoneClientOffer(for: installed)
        }
        .task {
            // The hint goes away by itself once the phone trusts this Mac.
            repeat {
                needsCable = await model.needsCableForPhoneClient(on: device)
                guard needsCable else { return }
                try? await Task.sleep(for: .seconds(2))
            } while !Task.isCancelled
        }
        .sheet(isPresented: $showsAppleSignIn) { AppleSignInSheet() }
    }

    @ViewBuilder private var introduction: some View {
        Section {
            fact("wifi", "Uygulamaları Mac olmadan yeniler, ama yalnızca iPhone bir Wi-Fi ağına bağlıyken. Mobil veride yenileyemez.")
            fact("square.stack.3d.up", "Ücretsiz bir hesabın iPhone'daki üç uygulama yerinden birini kaplar.")
            fact("calendar", "Ücretsiz hesapla kendi süresi de 7 günde dolar. Dolmadan iPhone'da açıp yenileyin; dolarsa Mac'ten yeniden kurmanız gerekir.")
            fact("key", "Apple ID parolanız gönderilmez. iPhone'a açık olan oturum, imzalama sertifikası, bu Mac'in eşleştirme kaydı ve kurulum kayıtları aktarılır.")
        } header: {
            Text(device.kind.naming("Preen'i iPhone'a Kur"))
        }

        Section("Kurduktan sonra") {
            StepRow(number: 1, text: "\(device.kind.naming("iPhone'da Geliştirici Modu kapalıysa Ayarlar › Gizlilik ve Güvenlik › Geliştirici Modu bölümünden açın."))")
            StepRow(number: 2, text: "\(device.kind.naming("iPhone sorarsa Ayarlar › Genel › VPN ve Aygıt Yönetimi bölümünde geliştiriciye güvenin."))")
            StepRow(number: 3, text: "\(device.kind.naming("iPhone'da Preen'i bir kez açın."))")
        }
    }

    private func fact(_ symbol: String, _ text: String.LocalizationValue) -> some View {
        Label {
            Text(device.kind.naming(text)).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private func install() {
        isPreparing = true
        problem = nil
        Task {
            defer { isPreparing = false }
            // The first check may not have answered yet.
            if await model.needsCableForPhoneClient(on: device) {
                needsCable = true
                return
            }
            do {
                try await model.installPhoneClient(on: device, sending: sendsCertificates ? certificates : [])
                dismiss()
            } catch {
                problem = describe(error)
            }
        }
    }
}
