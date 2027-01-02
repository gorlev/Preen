// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// The user's own certificates, in the settings.
struct CertificateListView: View {
    @Environment(PhoneModel.self) private var model
    @State private var isAdding = false
    @State private var removing: PhoneCertificate?

    var body: some View {
        List {
            ForEach(model.certificates) { certificate in
                NavigationLink { CertificateView(id: certificate.id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: certificate.name)
                        CertificateExpiry(certificate: certificate).font(.subheadline)
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                }
                .swipeActions(allowsFullSwipe: false) {
                    if !model.isBusy { Button("Sil", systemImage: "trash") { removing = certificate }.tint(.danger) }
                }
            }
            .listRowBackground(Color.fill)
        }
        .confirmsRemoval(of: $removing) { model.removeCertificate($0.id) }
        .quietGroups()
        .overlay {
            if model.certificates.isEmpty {
                ContentUnavailableView("Sertifika yok", systemImage: "signature",
                                       description: Text("Kendi .p12 sertifikanız ve profiliniz varsa uygulamaları Apple ID olmadan imzalayabilirsiniz."))
            }
        }
        .navigationTitle("Sertifikalar")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Sertifika Ekle") { isAdding = true }
                .buttonStyle(MainButtonStyle(isQuiet: !model.certificates.isEmpty))
                .disabled(model.isBusy)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))
        }
        .sheet(isPresented: $isAdding) { AddCertificateSheet { isAdding = false } }
        #if DEBUG
        .onAppear { if SampleScreen.requested == .addcertificate { isAdding = true } }
        #endif
    }
}

/// Until when apps signed with it open.
struct CertificateExpiry: View {
    let certificate: PhoneCertificate

    var body: some View { ExpiryText(date: certificate.expiresAt) }
}

private struct ExpiryText: View {
    let date: Date
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let isOver = date <= model.now()
        let date = DayText.withYear(date)
        if isOver {
            Text("\(date) tarihinde doldu").foregroundStyle(Color.warn)
        } else {
            Text("\(date) tarihine kadar").foregroundStyle(Color.muted)
        }
    }
}

/// One certificate: what it is for, a later profile, or its removal.
private struct CertificateView: View {
    @State var id: PhoneCertificate.ID
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picksProfile = false
    @State private var picksExtraProfile = false
    @State private var extraProblem: PhoneProblem?
    @State private var removing: PhoneCertificate?
    @State private var isRenewed = false
    @State private var problem: PhoneProblem?

    var body: some View {
        List {
            if let certificate = model.certificates.first(where: { $0.id == id }) {
                Section {
                    ValueRow(title: "Sertifika", value: certificate.commonName)
                    if let team = certificate.teamName { ValueRow(title: "Takım", value: team) }
                    ValueRow(title: "App ID", value: certificate.appID)
                    ValueRow(title: "Profilin bitişi", value: DayText.withYear(certificate.profileExpiresAt))
                    ValueRow(title: "Sertifikanın bitişi", value: DayText.withYear(certificate.certificateExpiresAt))
                }
                .listRowBackground(Color.fill)
                Section {
                    actions
                    if let problem {
                        ProblemNote(problem: problem, hides: [.openCertificates]).font(.subheadline).foregroundStyle(Color.warn)
                    } else if isRenewed {
                        Text("Yeni profil eklendi. Uygulamaları yenileyince süreleri uzar.").font(.footnote).foregroundStyle(Color.muted)
                    }
                }
                .listRowBackground(Color.fill)
                extraProfiles(of: certificate)
            }
        }
        .quietGroups()
        .navigationTitle(model.certificates.first { $0.id == id }?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picksProfile, allowedContentTypes: [.data]) { result in
            guard case .success(let file) = result else { return }
            Task { await add(file) }
        }
    }

    /// For extensions with an App ID of their own. Most people need none.
    private func extraProfiles(of certificate: PhoneCertificate) -> some View {
        Section {
            ForEach(certificate.extraProfiles ?? []) { profile in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: profile.appID)
                    ExpiryText(date: profile.expiresAt).font(.subheadline)
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .swipeActions(allowsFullSwipe: false) {
                    if !model.isBusy {
                        Button("Sil", systemImage: "trash") { model.removeExtraProfile(profile, from: id) }.tint(.danger)
                    }
                }
            }
            Button("Uzantı Profili Ekle") { picksExtraProfile = true }
                .frame(minHeight: 28)
                .disabled(model.isBusy)
                // A view can have only one importer.
                .fileImporter(isPresented: $picksExtraProfile, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                    guard case .success(let files) = result else { return }
                    Task { await addExtra(files) }
                }
            if let extraProblem {
                ProblemNote(problem: extraProblem, hides: [.openCertificates]).font(.subheadline).foregroundStyle(Color.warn)
            }
        } footer: {
            Text("Yalnızca widget veya klavye gibi uzantıları ayrı bir App ID isteyen uygulamalar için gerekir.")
        }
        .listRowBackground(Color.fill)
    }

    @ViewBuilder private var actions: some View {
        Button("Yeni Profil Ekle") { picksProfile = true }
            .frame(minHeight: 28)
            .disabled(model.isBusy)
        Button("Sertifikayı Sil", role: .destructive) { removing = model.certificates.first { $0.id == id } }
            .foregroundStyle(Color.danger)
            .frame(minHeight: 28)
            .disabled(model.isBusy)
            .confirmsRemoval(of: $removing) {
                model.removeCertificate($0.id)
                dismiss()
            }
    }

    private func addExtra(_ files: [URL]) async {
        extraProblem = nil
        for file in files {
            do {
                let picked = try await Task.detached { try PickedFile.read(file) }.value
                try await model.addExtraProfile(picked.data, to: id)
            } catch {
                extraProblem = .from(error)
            }
        }
    }

    private func add(_ file: URL) async {
        (problem, isRenewed) = (nil, false)
        do {
            let picked = try await Task.detached { try PickedFile.read(file) }.value
            id = try await model.replaceProfile(of: id, with: picked.data)
            isRenewed = true
        } catch {
            problem = .from(error)
        }
    }
}

extension View {
    func confirmsRemoval(of certificate: Binding<PhoneCertificate?>, remove: @escaping (PhoneCertificate) -> Void) -> some View {
        alert("“\(certificate.wrappedValue?.name ?? "")” silinsin mi?",
              isPresented: Binding(get: { certificate.wrappedValue != nil }, set: { if !$0 { certificate.wrappedValue = nil } }),
              presenting: certificate.wrappedValue) { certificate in
            Button("Sertifikayı Sil", role: .destructive) { remove(certificate) }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Bu sertifikayla imzalanan uygulamalar süreleri dolana kadar açılır, ama Preen onları yenileyemez.")
        }
    }
}
