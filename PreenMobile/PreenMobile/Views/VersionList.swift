// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Every version of an app that its source has, to install one of them or to
/// go back to it.
struct VersionList: View {
    private static let shortLength = 20

    let listing: SourcesModel.Listing
    @Environment(PhoneModel.self) private var model
    @State private var isExpanded = false
    @State private var showsAll = false

    var body: some View {
        let versions = listing.app.versions
        let installed = model.installed(listing)
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(showsAll ? versions[...] : versions.prefix(Self.shortLength)) { version in
                row(version, installed: installed)
            }
            if !showsAll, versions.count > Self.shortLength {
                Button("Tümünü Göster") { showsAll = true }.buttonStyle(TextButtonStyle())
            }
        } label: {
            SectionTitle(title: Text("Tüm Sürümler")).foregroundStyle(Color.primary).frame(minHeight: 44)
        }
        .tint(Color.muted)
    }

    private func row(_ version: AppVersion, installed: ManagedApp?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: version.version).monospacedDigit()
                if version.date > .distantPast {
                    Text(version.date, format: .dateTime.day().month().year()).font(.subheadline).foregroundStyle(Color.muted)
                }
            }
            Spacer()
            if let installed, installed.hasVersion(version.version) {
                Text("Kurulu").font(.subheadline).foregroundStyle(Color.muted).frame(minHeight: 44)
            } else if installed.map({ $0.isSignedHere && !$0.isPreen }) ?? true {
                Button("Kur") { model.offer(listing.app, version: version, from: listing.source, replacing: installed) }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityLabel(Text("\(listing.app.name) \(version.version), kur"))
                    .disabled(!model.canOfferApps)
            }
        }
        .padding(.vertical, 4)
    }
}
