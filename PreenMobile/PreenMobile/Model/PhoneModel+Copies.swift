// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The same app a second time, next to the first.
extension PhoneModel {
    /// What is on this phone or is about to be, for the number of a new copy.
    private var takenIdentifiers: [String] {
        deviceApps.map(\.bundleIdentifier) + apps.map(\.record.bundleIdentifier) + (state?.records.map(\.bundleIdentifier) ?? [])
    }

    private func nextCopy(of app: IncomingApp) -> (number: Int, bundleIdentifier: String) {
        let number = AppCopies.nextNumber(for: app.bundleIdentifier, among: takenIdentifiers)
        return (number, AppCopies.identifier(of: app.bundleIdentifier, number: number))
    }

    /// The bundle id to sign for. That of a new copy is always free, also
    /// after this phone was read again.
    func wantedIdentifier(for app: IncomingApp) -> String {
        app.installsCopy ? nextCopy(of: app).bundleIdentifier : app.bundleIdentifier
    }

    /// The copies there are already, in the order of their numbers.
    func copies(of app: IncomingApp) -> [ManagedApp] {
        copies(of: app.bundleIdentifier)
    }

    func copies(of bundleIdentifier: String) -> [ManagedApp] {
        guard !bundleIdentifier.isEmpty else { return [] }
        return apps.filter { AppCopies.isCopy($0.record.bundleIdentifier, of: bundleIdentifier) }
            .sorted { $0.record.bundleIdentifier.localizedStandardCompare($1.record.bundleIdentifier) == .orderedAscending }
    }

    /// Whether the app can be installed next to one that is there already.
    /// Apple ID signing gives every copy an App ID; a certificate needs a
    /// profile that covers the copy's.
    func offersCopy(of app: IncomingApp) -> Bool {
        guard app.preen == nil, !app.isForAppleTV, app.refusal == nil, !app.bundleIdentifier.isEmpty,
              app.bundleIdentifier != PhoneTransfer.phoneBundleIdentifier,
              AppCopies.fits(nextCopy(of: app).bundleIdentifier), isInstalled(app) else { return false }
        return copySigner(for: app) != nil
    }

    private func isInstalled(_ app: IncomingApp) -> Bool {
        let id = app.bundleIdentifier
        if app.requested != nil || installedApp(for: id) != nil || !copies(of: app).isEmpty { return true }
        // Without an Apple ID's team, one from the App Store has the same id.
        return certificate(for: app.signer) != nil && deviceApps.contains { $0.bundleIdentifier == id }
            || apps.contains { $0.record.bundleIdentifier == id }
    }

    /// What can sign a copy, preferably what was chosen.
    private func copySigner(for app: IncomingApp) -> SigningChoice? {
        var copy = app
        copy.installsCopy = true
        let fitting = signingChoices(for: copy).filter { choice in
            certificate(for: choice).map { $0.covers(wantedIdentifier(for: copy)) } ?? true
        }
        return fitting.first { $0 == app.signer } ?? fitting.first
    }

    /// Where the app in the sheet goes.
    enum Place: Hashable { case first, copy(ManagedApp.ID), newCopy }

    func place(of app: IncomingApp) -> Place {
        if app.installsCopy { return .newCopy }
        return copies(of: app).first { $0.id == app.requested }.map { .copy($0.id) } ?? .first
    }

    /// The user picked where the app in the sheet goes.
    func choose(_ place: Place) {
        guard var app = incoming, installation == nil, place != self.place(of: app) else { return }
        // Copies may be signed with something else.
        let isCopy = copies(of: app).contains { $0.id == app.requested }
        app.signer = place == .newCopy ? copySigner(for: app) : nil
        app.installsCopy = place == .newCopy
        switch place {
        case .copy(let id): app.requested = id
        case .first: if isCopy { app.requested = nil }
        case .newCopy: break
        }
        installProblem = nil
        incoming = completed(app)
    }

    /// The options the sheet starts with. A copy is told apart by its name.
    func startOptions(for app: IncomingApp, replacing record: InstallRecord?) -> SigningOptions {
        var options = InstallRules.options(for: app.version, replacing: record)
        if app.installsCopy { options.displayName = AppCopies.name(of: app.name, number: nextCopy(of: app).number) }
        return options
    }

    /// Whether the page of an installed app in a source offers a copy. It may
    /// have no other button that opens the install sheet.
    func offersCopy(of listing: SourcesModel.Listing) -> Bool {
        newCopy(of: listing).map(offersCopy) ?? false
    }

    func offerCopy(of listing: SourcesModel.Listing) {
        guard let app = newCopy(of: listing) else { return }
        show(app)
    }

    private func newCopy(of listing: SourcesModel.Listing) -> IncomingApp? {
        guard let version = offeredVersion(of: listing.app) else { return nil }
        var app = incoming(listing.app, version, listing.source)
        app.installsCopy = true
        app.signer = copySigner(for: app)
        return app
    }
}
