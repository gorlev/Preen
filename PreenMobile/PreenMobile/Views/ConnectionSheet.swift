// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Says what is missing before the work can go on. The Wi-Fi one closes by
/// itself once the phone has joined a network.
struct ConnectionSheet: View {
    let isPermission: Bool
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .largeTitle) private var glyphSize = 44

    var body: some View {
        FittedSheet(close: close) {
            Image(systemName: isPermission ? "network.slash" : "wifi")
                .font(.system(size: min(glyphSize, 72), weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(minHeight: 56)
                .padding(.bottom, 16)
                .accessibilityHidden(true)
            if isPermission {
                SheetText(title: Text("Yerel ağ izni gerekiyor"),
                          text: Text("Preen bu iPhone'a yerel ağ üzerinden bağlanır. Ayarlar'da Preen için Yerel Ağ'ı açın."))
            } else {
                SheetText(title: Text("Bir Wi-Fi ağına bağlanın"),
                          text: Text("Yenileme ve kurma yalnızca Wi-Fi'de çalışır. Herhangi bir ağ olur. Bağlanınca kaldığı yerden sürer."))
                Text("Bu iPhone'un kendi Kişisel Erişim Noktası Wi-Fi yerine geçmez.")
                    .font(.footnote)
                    .foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                if !model.interfaceReport.isEmpty { TechnicalDetails(text: model.interfaceReport) }
            }
        } actions: {
            if isPermission {
                Button("Ayarlar'ı Aç") {
                    close()
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
                .buttonStyle(MainButtonStyle())
            } else {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Wi-Fi bekleniyor").font(.body.weight(.medium))
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
            }
        }
        .task {
            if !isPermission { await model.waitForWiFi() }
        }
    }
}
