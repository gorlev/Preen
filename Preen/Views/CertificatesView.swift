// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct CertificatesView: View {
    @Environment(AppModel.self) private var model
    @State private var showImport = false
    @State private var showGuide = false

    var body: some View {
        Group {
            if model.certificates.isEmpty {
                VStack(spacing: 14) {
                    EmptyStateView(
                        symbol: "checkmark.seal",
                        title: "Sertifika yok",
                        message: "İmzalama için .p12 ve .mobileprovision dosyalarını içe aktar.",
                        actionTitle: "Sertifika İçe Aktar",
                        action: { showImport = true }
                    )
                    Button("Sertifika nasıl oluşturulur?", systemImage: "questionmark.circle") {
                        showGuide = true
                    }
                    .buttonStyle(.link)
                    .padding(.bottom, 40)
                }
            } else {
                List {
                    ForEach(model.certificates) { cert in
                        CertificateRow(cert: cert, isDefault: cert.id == model.defaultCertificateID) {
                            model.defaultCertificateID = cert.id
                        } onRemove: {
                            model.removeCertificate(cert)
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Sertifikalar")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Rehber", systemImage: "questionmark.circle") { showGuide = true }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("İçe Aktar", systemImage: "square.and.arrow.down") { showImport = true }
            }
        }
        .sheet(isPresented: $showImport) { ImportCertificateSheet() }
        .sheet(isPresented: $showGuide) { SigningGuideView() }
    }
}

struct CertificateRow: View {
    let cert: SigningCertificate
    let isDefault: Bool
    let onMakeDefault: () -> Void
    let onRemove: () -> Void

    private var statusColor: Color {
        if cert.isExpired { return .red }
        if cert.isExpiringSoon { return .orange }
        return .green
    }

    private var statusText: String {
        if cert.isExpired { return String(localized: "Süresi doldu") }
        if cert.isExpiringSoon { return String(localized: "\(cert.daysUntilExpiration) gün kaldı") }
        return String(localized: "Geçerli")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title)
                .foregroundStyle(statusColor)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(cert.name).fontWeight(.semibold)
                    if isDefault { Badge(text: "Varsayılan", systemImage: "star.fill", color: .accentColor) }
                }
                Text("\(cert.teamName) · \(cert.teamIdentifier)")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Badge(text: cert.platform.label, color: .secondary)
                    Badge(text: statusText, systemImage: "clock", color: statusColor)
                    if !cert.hasProvisioningProfile {
                        Badge(text: "Profil eksik", systemImage: "exclamationmark.triangle", color: .orange)
                    }
                }
            }
            Spacer()
            Menu {
                if !isDefault {
                    Button("Varsayılan Yap", systemImage: "star", action: onMakeDefault)
                }
                Button("Kaldır", systemImage: "trash", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 6)
    }
}
