// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("autoResign") private var autoResign = true
    @AppStorage("installAfterSign") private var installAfterSign = true

    var body: some View {
        TabView {
            Form {
                Section("İmzalama") {
                    Picker("Varsayılan sertifika", selection: Binding(
                        get: { model.defaultCertificateID },
                        set: { model.defaultCertificateID = $0 })) {
                        Text("Yok").tag(Optional<UUID>.none)
                        ForEach(model.certificates) { cert in
                            Text(cert.name).tag(Optional(cert.id))
                        }
                    }
                    Toggle("Süresi dolan sertifikaları otomatik yeniden imzala", isOn: $autoResign)
                    Toggle("İmzaladıktan sonra cihaza kur", isOn: $installAfterSign)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Genel", systemImage: "gearshape") }

            Form {
                Section("Preen Hakkında") {
                    LabeledContent("Sürüm", value: "0.1.0")
                    LabeledContent("Backend", value: "Mock (Faz 1)")
                }
                Section {
                    Text("Preen, kendi sertifikanla iOS/tvOS cihazlarına uygulama sideload etmen için bir geliştirici aracıdır.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Hakkında", systemImage: "info.circle") }
        }
    }
}
