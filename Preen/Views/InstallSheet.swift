// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// What an install sheet is operating on: an app from a source (needs a version
/// choice and a download) or an already-local library app / imported IPA.
enum InstallTarget: Identifiable {
    case store(StoreApp, sourceName: String?)
    case local(LibraryApp)

    var id: UUID {
        switch self {
        case .store(let app, _): return app.id
        case .local(let app): return app.id
        }
    }

    var name: String {
        switch self {
        case .store(let a, _): return a.name
        case .local(let a): return a.name
        }
    }
    var developerName: String {
        switch self {
        case .store(let a, _): return a.developerName
        case .local(let a): return a.developerName
        }
    }
    var bundleIdentifier: String {
        switch self {
        case .store(let a, _): return a.bundleIdentifier
        case .local(let a): return a.bundleIdentifier
        }
    }
    var iconURL: URL? {
        switch self {
        case .store(let a, _): return a.iconURL
        case .local(let a): return a.iconURL
        }
    }
    var iconSymbol: String {
        switch self {
        case .store(let a, _): return a.iconSymbol
        case .local(let a): return a.iconSymbol
        }
    }
    var tintHex: String {
        switch self {
        case .store(let a, _): return a.tintHex
        case .local(let a): return a.tintHex
        }
    }
    /// Selectable versions (source apps only); nil for local IPAs.
    var versions: [AppVersion]? {
        if case .store(let a, _) = self { return a.versions }
        return nil
    }
}

/// Configure and start a job: version (source apps), how to sign, where the
/// result goes (a device or a file), and the target device and certificate.
struct InstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    let target: InstallTarget
    @AppStorage("preen.lastDeviceUDID") private var lastDeviceUDID = ""
    @State private var selectedVersionID: UUID?
    @State private var selectedCertID: UUID?
    @State private var selectedDeviceID: UUID?
    /// The device the user picked here, by UDID. It is selected again when it
    /// was out of reach for a moment.
    @State private var pickedDeviceUDID: String?
    /// The first look-ups after the sheet opens; a device on Wi-Fi takes a
    /// few seconds to answer.
    @State private var isSearchingDevices = !SnapshotMode.isActive
    @State private var mode: SigningMode = .certificate
    @State private var destination: SigningDestination = .device
    @State private var removeExisting = false
    @State private var keepsData = true
    @State private var openWithJIT = false
    /// Sign with the Apple ID under the App ID of the installed copy, so it is
    /// updated and keeps its data. Nil, unless the user decides, means yes.
    @State private var updatesInPlace: Bool?
    /// The apps on the device are being read, to see which copy is there.
    @State private var isCheckingDevice = !SnapshotMode.isActive
    @State private var options = SigningOptions()
    /// The options taken from the last install, while the user has not
    /// changed them.
    @State private var savedOptions = SigningOptions()
    /// Where a second copy was chosen, by UDID. Another device may not have the
    /// first one.
    @State private var copyDeviceUDID: String?
    /// Tweaks picked before this sheet opened. They join the saved options.
    @State private var addedTweaks: [URL] = []
    /// Further devices to install on, by UDID.
    @State private var extraDevices: Set<String> = []
    @State private var showsOptions = false
    @State private var showAdvanced = false
    @State private var showAppleSignIn = false
    @State private var didChooseDefaultMode = false

    /// iOS or tvOS, read from the .ipa (remotely for source apps). Nil while
    /// detecting or when it cannot be told.
    @State private var appPlatform: AppPlatform?
    @State private var isDetectingPlatform = true
    /// The local .ipa has the App Store's encryption: it can only be installed
    /// with the signature it has.
    @State private var isEncrypted = false
    /// The app has a VPN or another network extension, which a free account
    /// cannot sign.
    @State private var hasNetworkExtension = false

    private var versions: [AppVersion] { target.versions ?? [] }
    private var selectedVersion: AppVersion? {
        versions.first { $0.id == selectedVersionID } ?? defaultVersion
    }

    /// The newest version the chosen device can run.
    private var defaultVersion: AppVersion? {
        guard let device = selectedDevice else { return versions.first }
        return versions.first { device.canRun(minimumOSVersion: $0.minOSVersion) } ?? versions.first
    }

    private var minimumOSVersion: String? {
        if case .local(let app) = target { return app.minOSVersion }
        return selectedVersion?.minOSVersion
    }

    /// Why this version cannot run on `device`, if it cannot.
    private func systemProblem(on device: Device?) -> String? {
        guard let device, let minimum = minimumOSVersion,
              mode == .keepSignature || !options.supportOlderOS,
              !device.canRun(minimumOSVersion: minimum) else { return nil }
        return AppModel.systemProblem(minimum: minimum, device: device)
    }

    private var otherDevices: [Device] {
        guard let selected = selectedDevice else { return [] }
        // The certificate and the app fit one platform, even while the app's
        // own platform is still unknown.
        return compatibleDevices.filter {
            $0.id != selected.id && ($0.kind == .appletv) == (selected.kind == .appletv)
        }
    }

    private var chosenExtraDevices: [Device] {
        guard selectedDevice != nil else { return [] }
        return otherDevices.filter { extraDevices.contains($0.udid) && systemProblem(on: $0) == nil }
    }

    /// Starts with the options of the last install, so an update keeps its
    /// tweaks, name and icon. Never replaces what the user has changed.
    private func applySavedOptions() {
        guard options == savedOptions.addingTweaks(addedTweaks) else { return }
        savedOptions = startOptions(for: copyPlace)
        options = savedOptions.addingTweaks(addedTweaks)
    }

    // MARK: Second copy

    /// Where the app goes when it is there already: in place of the first one,
    /// of a copy (by its bundle id on the device) or next to them.
    private enum CopyPlace: Hashable { case first, copy(String), new }

    /// Taken from the bundle id among the options, so that one typed there
    /// counts as well.
    private var copyIdentifier: String? {
        mode != .keepSignature && AppCopies.isCopy(options.bundleIdentifier, of: target.bundleIdentifier)
            ? options.bundleIdentifier : nil
    }

    private var copyPlace: CopyPlace {
        guard let copyIdentifier else { return .first }
        return installedCopies.first { InstallHistory.isSameBundle($0.bundleIdentifier, as: copyIdentifier) }
            .map { .copy($0.bundleIdentifier) } ?? .new
    }

    /// The copies this Mac can sign again under their bundle id.
    private var installedCopies: [DeviceApp] {
        (installedApps ?? []).filter { app in
            guard app.isSideloaded, let id = identifier(ofCopy: app.bundleIdentifier) else { return false }
            return [id, InPlaceUpdate.ownBundleIdentifier(for: id, team: model.appleSigningTeamID)].contains(app.bundleIdentifier)
        }
        .sorted { $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending }
    }

    /// The bundle id of an installed copy before signing added the team.
    private func identifier(ofCopy installed: String) -> String? {
        guard AppCopies.isCopy(installed, of: target.bundleIdentifier) else { return nil }
        return AppCopies.number(of: installed).map { AppCopies.identifier(of: target.bundleIdentifier, number: $0) }
    }

    private var nextCopyNumber: Int {
        let records = model.installRecords.filter { $0.deviceUDID == selectedDevice?.udid }.map(\.bundleIdentifier)
        return AppCopies.nextNumber(for: target.bundleIdentifier, among: (installedApps ?? []).map(\.bundleIdentifier) + records)
    }

    /// Whether the app can go in next to one that is there. Apple ID signing
    /// gives every copy an App ID; a certificate needs a profile that covers it.
    private var offersCopy: Bool {
        guard let installedApps, selectedDevice?.kind != .appletv, mode == .appleID || mode == .certificate,
              target.bundleIdentifier != PhoneTransfer.phoneBundleIdentifier else { return false }
        let new = AppCopies.identifier(of: target.bundleIdentifier, number: nextCopyNumber)
        guard AppCopies.fits(new), covers(new) ?? false else { return false }
        let known = existingInstall(on: selectedDevice)?.bundleIdentifier
        return !installedCopies.isEmpty || installedApps.contains { app in
            // The App Store's has another id than Apple ID signing gives.
            (app.isSideloaded || mode == .certificate)
                && (app.bundleIdentifier == known || InstallHistory.isSameBundle(app.bundleIdentifier, as: target.bundleIdentifier))
        }
    }

    /// Nil while it is not known what the certificate's profile is for.
    private func covers(_ bundleIdentifier: String) -> Bool? {
        guard mode == .certificate else { return true }
        return selectedCert.flatMap(model.applicationIdentifier(of:)).map { AppCopies.covers($0, bundleIdentifier) }
    }

    private var isCopyCovered: Bool { copyIdentifier.flatMap(covers) ?? true }

    /// What an install there starts with. A copy is told apart by its name.
    private func startOptions(for place: CopyPlace) -> SigningOptions {
        var start = InstallHistory.options(from: record(for: place), installing: versionPlaceholder)
        switch place {
        case .first: break
        case .copy(let id):
            start.bundleIdentifier = identifier(ofCopy: id) ?? id
            if start.displayName.isEmpty { start.displayName = installedApps?.first { $0.bundleIdentifier == id }?.name ?? "" }
        case .new:
            start.bundleIdentifier = copyIdentifier ?? AppCopies.identifier(of: target.bundleIdentifier, number: nextCopyNumber)
            let number = AppCopies.number(of: start.bundleIdentifier) ?? nextCopyNumber
            start.displayName = AppCopies.name(of: target.name, number: number)
        }
        return start
    }

    private func record(for place: CopyPlace) -> InstallRecord? {
        switch place {
        case .first:
            return selectedDevice.flatMap { model.lastInstall(of: target.bundleIdentifier, on: $0.udid) }
                ?? model.lastInstall(of: target.bundleIdentifier, on: nil)
        case .copy(let id):
            return model.installRecords.first { $0.bundleIdentifier == id && $0.deviceUDID == selectedDevice?.udid }
        case .new: return nil
        }
    }

    private func choose(_ place: CopyPlace) {
        let old = copyPlace
        guard place != old else { return }
        // A new copy takes the next number, not that of the one left behind.
        let (isUnchanged, hadDefaultName) = (options == savedOptions.addingTweaks(addedTweaks), options.displayName == savedOptions.displayName)
        options.bundleIdentifier = ""
        savedOptions = startOptions(for: place)
        if isUnchanged {
            options = savedOptions.addingTweaks(addedTweaks)
        } else {
            options.bundleIdentifier = savedOptions.bundleIdentifier
            if hadDefaultName { options.displayName = savedOptions.displayName }
        }
        copyDeviceUDID = place == .first ? nil : selectedDevice?.udid
        (removeExisting, updatesInPlace) = (false, nil)
        // A copy that is there may be signed with something else.
        if place != .new, old != .new || place != .first, let record = record(for: place), record.mode != .keepSignature, canUseMethod(of: record) {
            useMethod(of: record)
        }
    }

    private var connectedDevices: [Device] { model.devices.filter(\.isConnected) }

    /// Connected devices this app can run on. All of them while the platform
    /// is unknown; the install checks again after the download.
    private var compatibleDevices: [Device] {
        connectedDevices.filter { appPlatform?.supports($0.kind) ?? true }
    }

    private var selectedDevice: Device? {
        guard destination == .device else { return nil }
        return compatibleDevices.first { $0.id == selectedDeviceID } ?? compatibleDevices.first
    }

    /// The device kind the certificate's profile has to target: the chosen
    /// device's, or the app platform's otherwise.
    private var profileKind: Device.Kind? {
        selectedDevice?.kind ?? appPlatform?.profilePlatformKind
    }

    /// Only certificates whose profile targets the right platform can be
    /// picked: an iOS profile can never install on Apple TV and vice versa.
    private var compatibleCertificates: [SigningCertificate] {
        guard let kind = profileKind else { return model.certificates }
        return model.certificates.filter { $0.supports(kind) }
    }

    private var selectedCert: SigningCertificate? {
        guard mode == .certificate else { return nil }
        let certs = compatibleCertificates
        return certs.first { $0.id == selectedCertID }
            ?? certs.first { !$0.isExpired && fitsInstalledCopy($0) }
            ?? certs.first { $0.id == model.defaultCertificate?.id }
            ?? certs.first
    }

    /// Whether an app signed with this certificate updates the installed copy.
    private func fitsInstalledCopy(_ certificate: SigningCertificate) -> Bool {
        guard let installed = installedApps?.first(where: { $0.bundleIdentifier == baseBundleIdentifier })?
            .applicationIdentifier else { return false }
        return model.applicationIdentifier(of: certificate) == installed
    }

    private var canStart: Bool {
        guard !isDetectingPlatform, target.versions == nil || selectedVersion != nil else { return false }
        if isEncrypted && mode != .keepSignature { return false }
        if mode == .certificate && selectedCert == nil { return false }
        if mode == .appleID && !model.isSignedInWithAppleID { return false }
        if destination == .device && (selectedDevice == nil || systemProblem(on: selectedDevice) != nil) { return false }
        if isRefusedByDevice || waitsForDevice || !isCopyCovered { return false }
        return true
    }

    private var startTitle: LocalizedStringKey {
        if destination == .file { return "İmzala ve Kaydet…" }
        if mode == .keepSignature || removeExisting { return "Kur" }
        if updatesInstalledCopy { return "Güncelle" }
        return otherCopy == nil ? "Kur" : "Ayrı Kur"
    }

    /// The newest install of this app on `device` by Preen, whatever it was
    /// signed with. Apple ID installs carry the team id after the original
    /// identifier, so those count too.
    private func existingInstall(on device: Device?) -> InstallRecord? {
        guard let device else { return nil }
        if let copyIdentifier {
            return model.installRecords.first {
                $0.deviceUDID == device.udid && InstallHistory.isSameBundle($0.bundleIdentifier, as: copyIdentifier)
            }
        }
        return model.lastInstall(of: target.bundleIdentifier, on: device.udid)
    }

    /// The bundle id this install will give the app on the device. iOS treats
    /// a different id as a different app, so it decides between replacing the
    /// installed copy and adding a second one.
    private var plannedBundleIdentifier: String {
        if mode == .keepSignature { return target.bundleIdentifier }
        if let inPlace { return inPlace.bundleIdentifier }
        return mode == .appleID ? appleBundleIdentifier : baseBundleIdentifier
    }

    private var baseBundleIdentifier: String {
        options.bundleIdentifier.isEmpty ? target.bundleIdentifier : options.bundleIdentifier
    }

    /// The bundle id Apple ID signing gives the app: the team id is added.
    private var appleBundleIdentifier: String {
        signsForNotifications ? baseBundleIdentifier
            : InPlaceUpdate.ownBundleIdentifier(for: baseBundleIdentifier, team: model.appleSigningTeamID)
    }

    /// Apple allows push notifications only a paid team. A second copy cannot
    /// have the app's own bundle id, which they need.
    private var offersNotifications: Bool {
        mode == .appleID && copyIdentifier == nil && model.isSignedInWithAppleID && model.appleTeamIsFree == false && profileKind != .appletv
    }

    /// The app gets a distribution certificate and keeps its own bundle id.
    private var signsForNotifications: Bool { offersNotifications && options.signsForNotifications }

    /// The apps on the chosen device, once it has listed them.
    private var installedApps: [DeviceApp]? {
        guard destination == .device, let device = selectedDevice, let list = model.appList(for: device),
              list.loadedAt != nil else { return nil }
        return list.apps
    }

    /// The copy this install would replace, as the device reports it.
    private var replacedApp: DeviceApp? {
        installedApps?.first { $0.bundleIdentifier == plannedBundleIdentifier }
    }

    /// How a copy that has another bundle id than Apple ID signing would give
    /// it can be updated with the signed-in Apple ID, if it can.
    private var possibleInPlace: InPlaceUpdate? {
        guard destination == .device, model.isSignedInWithAppleID, let device = selectedDevice else { return nil }
        let record = existingInstall(on: device)
        if signsForNotifications {
            guard let apps = installedApps else {
                return record.flatMap(InPlaceUpdate.init(repeating:)).flatMap {
                    $0.bundleIdentifier == baseBundleIdentifier ? $0 : nil
                }
            }
            return apps.first { $0.bundleIdentifier == baseBundleIdentifier }
                .flatMap { InPlaceUpdate(replacing: $0, team: model.appleSigningTeamID) }
        }
        guard let apps = installedApps else { return record.flatMap(InPlaceUpdate.init(repeating:)) }
        return InPlaceUpdate.find(baseBundleIdentifier, isCustom: !options.bundleIdentifier.isEmpty,
                                  record: record, in: apps, team: model.appleSigningTeamID)
    }

    /// The app is on the device twice: as it was, and as Apple ID signing
    /// installs it. Either one can be updated.
    private var hasTwoCopies: Bool {
        !signsForNotifications && possibleInPlace != nil && (installedApps ?? []).contains { $0.bundleIdentifier == appleBundleIdentifier }
    }

    /// Updating the copy that is there is what an install does unless the user
    /// asks for a separate app.
    private var prefersInPlace: Bool {
        signsForNotifications || (updatesInPlace ?? possibleInPlace?.isPreferred(
            for: baseBundleIdentifier, record: existingInstall(on: selectedDevice),
            in: installedApps ?? [], team: model.appleSigningTeamID) ?? true)
    }

    private var inPlace: InPlaceUpdate? {
        mode == .appleID && prefersInPlace ? possibleInPlace : nil
    }

    /// The `application-identifier` this install gets, when it is known.
    private var plannedIdentifier: String? {
        guard options.entitlementsURL == nil else { return nil }
        switch mode {
        case .appleID:
            // Its App ID has the team id also where the bundle id has not.
            return model.appleSigningTeamID.map { team in
                "\(team).\(inPlace?.appID ?? InPlaceUpdate.ownBundleIdentifier(for: plannedBundleIdentifier, team: team))"
            }
        case .certificate: return selectedCert.flatMap(model.applicationIdentifier(of:))
        case .adhoc, .keepSignature: return nil
        }
    }

    /// Whether iOS will refuse this install as an update of the copy that is
    /// there. It compares the application-identifier; two certificates of a
    /// team can share one. Without it, another method or certificate counts
    /// as different.
    private func signsDifferently(from record: InstallRecord?) -> Bool {
        guard mode != .keepSignature else { return false }
        if meetsAppStoreCopy { return true }
        let installed = replacedApp?.applicationIdentifier ?? record.flatMap(model.applicationIdentifier(of:))
        if let installed, let plannedIdentifier { return installed != plannedIdentifier }
        guard let record else { return false }
        if record.mode != mode { return true }
        return mode == .certificate && record.certificateID != selectedCert?.id
    }

    /// Under its own bundle id the app would have to replace the one from the
    /// App Store, which iOS does not allow.
    private var meetsAppStoreCopy: Bool {
        signsForNotifications && replacedApp?.isSideloaded == false
    }

    /// The copy on the device has the identity this install gets, so it is
    /// updated and there is no reason to remove it.
    private var updatesInstalledCopy: Bool {
        guard let installed = replacedApp?.applicationIdentifier else { return false }
        return installed == plannedIdentifier
    }

    /// Removing the installed copy only makes sense when there is one that this
    /// install cannot update, or when that is not known.
    private var offersRemoval: Bool {
        if removeExisting { return true }
        if isCheckingDevice || updatesInstalledCopy { return false }
        return installedApps == nil || replacedApp != nil
    }

    /// Whether iOS may refuse this install on one of the further devices.
    private func mayRefuse(_ record: InstallRecord) -> Bool {
        let installed = model.applicationIdentifier(of: record)
        if mode == .appleID {
            // Any copy of the team is updated under its own App ID.
            guard let installed, let team = model.appleSigningTeamID else { return record.mode != .appleID }
            return !installed.hasPrefix(team + ".")
        }
        if let installed, let plannedIdentifier { return installed != plannedIdentifier }
        return record.mode != mode || (mode == .certificate && record.certificateID != selectedCert?.id)
    }

    /// The device has a copy that iOS will not let this install replace, so
    /// there is no point in uploading it.
    private var isRefusedByDevice: Bool {
        if meetsAppStoreCopy { return !removeExisting }
        guard !removeExisting, let installed = replacedApp?.applicationIdentifier,
              let plannedIdentifier else { return false }
        return installed != plannedIdentifier
    }

    /// Whether the method of `record` can still be chosen (its certificate
    /// may have been removed since).
    private func canUseMethod(of record: InstallRecord) -> Bool {
        guard record.mode == .certificate else { return true }
        return record.certificateID.map { id in model.certificates.contains { $0.id == id } } ?? false
    }

    /// Picks the signing method (and certificate) the app was installed with
    /// on this device before, so installing again replaces that copy.
    private func useMethod(of record: InstallRecord) {
        mode = record.mode
        updatesInPlace = nil
        if record.mode == .certificate, let id = record.certificateID,
           model.certificates.contains(where: { $0.id == id }) {
            selectedCertID = id
        }
    }

    /// JIT needs a development signature: an Apple ID always gives one, a
    /// certificate only with a development profile.
    private var signatureAllowsJIT: Bool {
        switch mode {
        case .appleID: return !signsForNotifications
        case .certificate: return selectedCert?.platform == .development
        case .adhoc, .keepSignature: return false
        }
    }

    /// Packages from a repository are named `package_version_architecture.deb`.
    private var injectionNames: String {
        options.injections.map { url in
            let name = url.deletingPathExtension().lastPathComponent
            return url.pathExtension == "deb" ? String(name.prefix { $0 != "_" }) : name
        }.joined(separator: ", ")
    }

    /// Why the JIT switch is off limits, or what it is for.
    private var jitNote: String {
        if signsForNotifications {
            return String(localized: "Bildirimler için imzalanan uygulamalar JIT ile açılamaz.")
        }
        if !signatureAllowsJIT {
            return mode == .adhoc
                ? String(localized: "Ad-hoc imzalı uygulamalar JIT ile açılamaz.")
                : String(localized: "JIT için geliştirme profili olan bir sertifika gerekir; bu sertifikanın profili dağıtım veya Ad Hoc profili.")
        }
        if openWithJIT {
            return String(localized: "JIT yalnızca bu açılış için geçerlidir. Sonraki açılışlarda uygulamayı Kütüphane'den veya Cihazlar'dan JIT ile açın.")
        }
        return String(localized: "Emülatör ve sanal makine gibi uygulamaların hızlı çalışması için.")
    }

    /// Selects the device picked in this sheet, or else the last-used one, as
    /// soon as it is connected and can run this app.
    private func restoreSelection() {
        let preferred = pickedDeviceUDID ?? lastDeviceUDID
        if let device = compatibleDevices.first(where: { $0.udid == preferred }) {
            selectedDeviceID = device.id
        } else if !compatibleDevices.contains(where: { $0.id == selectedDeviceID }) {
            selectedDeviceID = compatibleDevices.first?.id
        }
    }

    /// Reads the apps on the chosen device again. A device on Wi-Fi may miss
    /// the first request, so it is asked a few times.
    private func checkInstalledApps() async {
        guard !SnapshotMode.isActive, let device = selectedDevice else { return }
        isCheckingDevice = true
        for attempt in 1...4 where !Task.isCancelled {
            await model.loadInstalledApps(for: device)
            // Another page may be reading the list at this moment.
            while model.appList(for: device)?.isLoading == true, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
            if model.appList(for: device)?.error == nil { break }
            if attempt < 4 { try? await Task.sleep(for: .seconds(3)) }
        }
        if !Task.isCancelled { isCheckingDevice = false }
    }

    /// Preen installed this app on the device before, and how to sign it now
    /// depends on what is there.
    private var waitsForDevice: Bool {
        destination == .device && mode != .keepSignature && isCheckingDevice && existingInstall(on: selectedDevice) != nil
    }

    private var lacksVPN: Bool {
        mode == .appleID && hasNetworkExtension && !options.removeExtensions && model.isSignedInWithAppleID
            && model.appleTeamIsFree == true
    }

    private func detectPlatform() async {
        isDetectingPlatform = true
        hasNetworkExtension = false
        switch target {
        case .store(let app, _):
            if let version = selectedVersion {
                appPlatform = await model.platform(of: app, version: version)
                hasNetworkExtension = await model.hasNetworkExtension(app, version: version)
            }
        case .local(let app):
            appPlatform = await model.platform(of: app)
            if let url = app.localIPAURL { isEncrypted = await model.isEncrypted(url) }
            hasNetworkExtension = await model.hasNetworkExtension(app)
        }
        isDetectingPlatform = false
        restoreSelection()
    }

    /// "tvOS" for Apple TV, "iOS" for iPhone and iPad.
    private var profileOSName: String {
        profileKind == .appletv ? "tvOS" : "iOS"
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section { header }

                Section {
                    if target.versions != nil {
                        Picker("Sürüm", selection: Binding(
                            get: { selectedVersion?.id },
                            set: { selectedVersionID = $0 })) {
                            ForEach(versions) { v in
                                Text(verbatim: versionTitle(v)).tag(Optional(v.id))
                            }
                        }
                    }
                    if destination == .device { deviceRow }
                    if offersCopy || copyIdentifier != nil { copyRow }
                } footer: {
                    outcomeLabel
                }

                missingSignerSection
                if lacksVPN {
                    Section {
                        Label(AppModel.freeAccountVPNText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                installedCopySection

                if !options.injections.isEmpty {
                    Section {
                        LabeledContent("Eklenecek tweak'ler", value: injectionNames)
                        if mode == .keepSignature {
                            Label("Mevcut imza korunurken tweak eklenemez. Başka bir imzalama yöntemi seçin.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Section {
                    optionsHeader
                    if showsOptions {
                        signingRows
                        targetRows
                        if destination == .device && mode != .keepSignature { installRows }
                        if mode != .keepSignature { advancedRow }
                    }
                }
            }
            .formStyle(.grouped)
            // As tall as what it shows, up to a height that fits a small window;
            // then it scrolls.
            .frame(minHeight: min(formHeight, 380), idealHeight: formHeight, maxHeight: formHeight)
            .task(id: selectedVersion?.id) { await detectPlatform() }
            // Devices are otherwise only looked for on the Devices page.
            .task { await model.watchDevices() }
            // What is on the device decides whether this install can update it.
            .task(id: selectedDevice?.udid) {
                await checkInstalledApps()
            }
            .task {
                try? await Task.sleep(for: .seconds(12))
                isSearchingDevices = false
            }
            .onAppear { if SnapshotMode.page == "installAdvanced" { showAdvanced = true } }
            .onChange(of: model.devices) { restoreSelection() }
            .onChange(of: selectedDevice?.udid) { _, new in
                if let new, let copyDeviceUDID, new != copyDeviceUDID { choose(.first) }
                applySavedOptions()
            }
            .onChange(of: selectedVersion?.id) { applySavedOptions() }
            .onChange(of: mode) { _, new in
                if new == .keepSignature || new == .appleID { destination = .device }
            }
            .onAppear {
                // Apple ID first when signed in, or when nothing is set up yet
                // (the sheet then offers to sign in).
                guard !didChooseDefaultMode else { return }
                didChooseDefaultMode = true
                addedTweaks = router.pendingInjections
                options = savedOptions.addingTweaks(addedTweaks)
                router.pendingInjections = []
                openWithJIT = model.opensWithJIT(target.bundleIdentifier)
                let device = compatibleDevices.first(where: { $0.udid == lastDeviceUDID }) ?? selectedDevice
                if let preferred = router.preferredSigningMode {
                    mode = preferred
                    router.preferredSigningMode = nil
                } else if let record = existingInstall(on: device), record.mode != .keepSignature {
                    // Installing again should replace the copy on the device,
                    // not add a second one under another identifier.
                    useMethod(of: record)
                } else if model.isSignedInWithAppleID || model.certificates.isEmpty {
                    mode = .appleID
                }
                applySavedOptions()
                if SnapshotMode.page == "installCopy" { choose(.new) }
            }

            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(startTitle) { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
            .padding(20)
        }
        .frame(width: 480)
        .noInitialFocus()
        .sheet(isPresented: $showAppleSignIn) { AppleSignInSheet() }
        .sheet(isPresented: $showAdvanced) {
            AdvancedSigningOptionsSheet(options: $options, target: target,
                                        versionPlaceholder: versionPlaceholder,
                                        appPlatform: appPlatform)
        }
    }

    private var versionPlaceholder: String {
        if case .local(let app) = target { return app.version }
        return selectedVersion?.version ?? "1.0"
    }

    // MARK: Sections

    private var formHeight: CGFloat {
        if showsOptions { return 600 }
        var height: CGFloat = target.versions == nil ? 245 : 285
        if offersCopy || copyIdentifier != nil { height += copyPlace == .new ? 75 : 40 }
        if needsSigner { height += 80 }
        if lacksVPN { height += 80 }
        switch installedCopyIssue {
        case .refused: height += 190
        case .second: height += 80
        case nil: break
        }
        if !options.injections.isEmpty { height += 60 }
        return height
    }

    /// Opens and closes everything that usually stays as it is, and names the
    /// choices that matter while it is closed.
    private var optionsHeader: some View {
        DisclosureRow(title: "Seçenekler", summary: optionsSummary, isOpen: $showsOptions)
    }

    private var optionsSummary: String {
        var parts: [String]
        switch mode {
        case .appleID: parts = [String(localized: "Apple ID ile imzalanır")]
        case .certificate: parts = [selectedCert?.name ?? String(localized: "Sertifika yok")]
        case .adhoc: parts = [String(localized: "Ad-hoc imzalanır")]
        case .keepSignature: parts = [String(localized: "Mevcut imza korunur")]
        }
        if signsForNotifications { parts.append(String(localized: "Bildirimler")) }
        if destination == .device {
            if openWithJIT && signatureAllowsJIT { parts.append("JIT") }
            parts += chosenExtraDevices.map { "+ \($0.name)" }
        }
        if mode != .keepSignature, options.changeCount > 0 {
            parts.append(String(localized: "\(options.changeCount) değişiklik"))
        }
        return parts.joined(separator: " · ")
    }

    /// The chosen method cannot sign yet: nobody is signed in, or there is no
    /// certificate for this device.
    private var needsSigner: Bool {
        switch mode {
        case .appleID: return !model.isSignedInWithAppleID
        case .certificate: return compatibleCertificates.isEmpty
        case .adhoc, .keepSignature: return false
        }
    }

    @ViewBuilder private var missingSignerSection: some View {
        if needsSigner {
            Section {
                if mode == .appleID {
                    LabeledContent("Apple ID") {
                        Button("Giriş Yap…") { showAppleSignIn = true }
                    }
                } else {
                    LabeledContent("Sertifika") {
                        HStack {
                            if !model.certificates.isEmpty {
                                Text("Uygun sertifika yok").foregroundStyle(.secondary)
                            }
                            Button("Sertifika İçe Aktar…") { router.present(.importCertificate) }
                        }
                    }
                }
            } footer: {
                if mode == .appleID, let note = signingNote {
                    Label(note.text, systemImage: note.symbol).foregroundStyle(note.color)
                }
            }
        }
    }

    @ViewBuilder private var signingRows: some View {
        Picker("İmza", selection: $mode) {
            Text("Apple ID ile imzala").tag(SigningMode.appleID)
            Text("Sertifikayla imzala").tag(SigningMode.certificate)
            Text("Ad-hoc imzala").tag(SigningMode.adhoc)
            Text("Mevcut imzayı koru").tag(SigningMode.keepSignature)
        }
        if mode == .appleID, let email = model.appleEmail {
            LabeledContent("Apple ID", value: email)
        }
        if offersNotifications {
            Toggle(isOn: $options.signsForNotifications) {
                Text("Bildirimler için imzala")
                Text("Anlık bildirimler dağıtım sertifikası ister; hesabınızda yoksa Preen bir tane oluşturur. Uygulama kendi bundle ID'siyle kurulur, bu yüzden App Store sürümüyle yan yana duramaz. Bazı uygulamalar yine de bildirim alamaz.")
            }
        }
        if mode == .certificate, !compatibleCertificates.isEmpty {
            Picker("Sertifika", selection: Binding(
                get: { selectedCert?.id },
                set: { selectedCertID = $0 })) {
                ForEach(compatibleCertificates) { cert in
                    Text(cert.name).tag(Optional(cert.id))
                }
            }
        }
        if !needsSigner, let note = signingNote, !note.isProblem {
            Label(note.text, systemImage: note.symbol)
                .font(.subheadline)
                .foregroundStyle(note.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var targetRows: some View {
        Picker("Hedef", selection: $destination) {
            Text("Cihaza kur").tag(SigningDestination.device)
            Text("IPA olarak kaydet").tag(SigningDestination.file)
        }
        .pickerStyle(.segmented)
        .disabled(mode == .keepSignature || mode == .appleID)

        ForEach(otherDevices) { device in
            let problem = systemProblem(on: device)
            Toggle(isOn: Binding(
                get: { problem == nil && extraDevices.contains(device.udid) },
                set: { if $0 { extraDevices.insert(device.udid) } else { extraDevices.remove(device.udid) } })) {
                Text("Ayrıca kur: \(deviceTitle(device))")
                if let problem {
                    Text(problem)
                } else if let record = existingInstall(on: device), mode != .keepSignature, mayRefuse(record) {
                    Text("Burada başka bir imzayla kurulu; üzerine kurulamayabilir.")
                }
            }
            .disabled(problem != nil)
        }
    }

    @ViewBuilder private var installRows: some View {
        if hasTwoCopies, mode == .appleID, let update = possibleInPlace {
            Picker("Güncellenecek kopya", selection: Binding(
                get: { prefersInPlace }, set: { updatesInPlace = $0 })) {
                Text(verbatim: update.bundleIdentifier).tag(true)
                Text(verbatim: appleBundleIdentifier).tag(false)
            }
        }
        if offersRemoval {
            Toggle(isOn: $removeExisting) {
                Text("Önce cihazdaki mevcut sürümü kaldır")
                Text("Farklı bir imzayla kurulu kopyayı ve verilerini önce siler; aksi halde kurulum başarısız olur.")
                firstDeviceOnlyNote
            }
        }
        if removeExisting {
            // iOS lets data be written back only to an app signed for
            // development, as with JIT.
            Toggle(isOn: Binding(
                get: { keepsData && signatureAllowsJIT }, set: { keepsData = $0 })) {
                Text("Uygulama verilerini koru")
                Text(signsForNotifications
                     ? "Bildirimler için imzalanan uygulamaya veriler geri konamaz. Bu imzayla veriler silinir."
                     : !signatureAllowsJIT
                     ? "Bunun için Apple ID veya geliştirme profili olan bir sertifika gerekir. Bu imzayla veriler silinir."
                     : "Dosyalar ve ayarlar önce Mac'e yedeklenir, kurulumdan sonra geri konur. Yedek alınamazsa hiçbir şey silinmez. Anahtar Zinciri'ndeki oturumlar taşınmaz.")
            }
            .disabled(!signatureAllowsJIT)
        }
        Toggle(isOn: Binding(
            get: { openWithJIT && signatureAllowsJIT }, set: { openWithJIT = $0 })) {
            Text("Kurduktan sonra JIT ile aç")
            Text(jitNote)
        }
        .disabled(!signatureAllowsJIT)
    }

    /// A switch for the second copy, and a choice once there are several.
    @ViewBuilder private var copyRow: some View {
        if installedCopies.isEmpty {
            Toggle(isOn: Binding(get: { copyIdentifier != nil }, set: { choose($0 ? .new : .first) })) {
                Text("İkinci kopya olarak kur")
                if copyPlace == .new { copyNote }
            }
        } else {
            Picker(selection: Binding(get: { copyPlace }, set: { choose($0) })) {
                Text(target.name).tag(CopyPlace.first)
                ForEach(installedCopies) { Text(verbatim: $0.name).tag(CopyPlace.copy($0.bundleIdentifier)) }
                Text("Yeni Kopya").tag(CopyPlace.new)
            } label: {
                Text("Kopya")
                if copyPlace == .new { copyNote }
            }
        }
    }

    private var copyNote: some View {
        Text("Verileri ve oturumu ayrı olur. Bazı uygulamalar kopya olarak çalışmaz.")
    }

    @ViewBuilder private var firstDeviceOnlyNote: some View {
        if let device = selectedDevice, !chosenExtraDevices.isEmpty {
            Text("Yalnızca \(device.name) için geçerlidir.")
        }
    }

    @ViewBuilder private var advancedRow: some View {
        LabeledContent {
            HStack {
                if options.changeCount > 0 {
                    Text("\(options.changeCount) değişiklik").foregroundStyle(.secondary)
                }
                Button("Düzenle…") { showAdvanced = true }
            }
        } label: {
            Text("Gelişmiş Seçenekler")
            if options.changeCount > 0 && options == savedOptions && copyPlace != .new {
                Text("Son kurulumdaki seçenekler kullanılıyor.")
            }
        }
    }

    @ViewBuilder private var deviceRow: some View {
        if connectedDevices.isEmpty {
            LabeledContent("Cihaz") {
                Text(isSearchingDevices ? "Cihazlar aranıyor…" : "Bağlı cihaz yok")
                    .foregroundStyle(.secondary)
            }
        } else if compatibleDevices.isEmpty {
            LabeledContent("Cihaz") {
                Text(appPlatform == .tvos ? "Bağlı Apple TV yok" : "Bağlı iPhone veya iPad yok")
                    .foregroundStyle(.secondary)
            }
        } else {
            Picker("Cihaz", selection: Binding(
                get: { selectedDevice?.id },
                set: { id in
                    selectedDeviceID = id
                    pickedDeviceUDID = compatibleDevices.first { $0.id == id }?.udid
                })) {
                ForEach(compatibleDevices) { device in
                    Text(verbatim: deviceTitle(device)).tag(Optional(device.id))
                }
            }
        }
    }

    private func deviceTitle(_ device: Device) -> String {
        device.osVersion.isEmpty ? device.name : "\(device.name) · \(device.kind.osName) \(device.osVersion)"
    }

    private func versionTitle(_ version: AppVersion) -> String {
        let title = "\(version.version) · \(formatBytes(version.sizeBytes))"
        guard let minimum = version.minOSVersion, let device = selectedDevice,
              !device.canRun(minimumOSVersion: minimum) else { return title }
        return "\(title) · \(device.kind.osName) \(minimum)+"
    }

    private struct Note {
        var text: String
        var symbol: String
        var color: Color
        /// Something to act on, rather than background.
        var isProblem: Bool { color != .secondary }

        init(_ text: String, _ symbol: String, _ color: Color) {
            self.text = text
            self.symbol = symbol
            self.color = color
        }
    }

    /// A copy on the device that this install does not touch, so that it adds
    /// a second app next to it.
    private var otherCopy: DeviceApp? {
        guard mode == .appleID, inPlace == nil, let apps = installedApps, replacedApp == nil else { return nil }
        if signsForNotifications {
            let own = InPlaceUpdate.ownBundleIdentifier(for: baseBundleIdentifier, team: model.appleSigningTeamID)
            return apps.first { $0.bundleIdentifier == own }
        }
        return apps.first { $0.bundleIdentifier == baseBundleIdentifier }
    }

    /// What the button will do, or what keeps it from working: the one line
    /// that is always shown.
    private var outcome: Note? {
        if let note = signingNote, note.isProblem { return note }
        if let note = targetNote, note.isProblem { return note }
        if destination == .file {
            return Note(String(localized: "Uygulama imzalanır ve bir IPA dosyası olarak kaydedilir."), "doc", .secondary)
        }
        guard selectedDevice != nil, !needsSigner else { return nil }
        if !isCopyCovered {
            return Note(String(localized: "Bu sertifikanın profili ikinci kopyayı kapsamıyor. Bunun için tüm uygulamalar için geçerli (wildcard) bir profil gerekir."),
                        "exclamationmark.triangle.fill", .orange)
        }
        if mode == .adhoc || mode == .keepSignature { return signingNote }
        if removeExisting {
            return keepsData && signatureAllowsJIT
                ? Note(String(localized: "Cihazdaki kopya silinip yeniden kurulur; verileri yedekten geri konur."),
                       "arrow.triangle.2.circlepath", .secondary)
                : Note(String(localized: "Cihazdaki kopya verileriyle birlikte silinir, sonra yeniden kurulur."),
                       "trash", .orange)
        }
        // The section below says it.
        if installedCopyIssue != nil { return nil }
        if updatesInstalledCopy, let copy = replacedApp {
            return Note(copy.version == versionPlaceholder
                        ? String(localized: "Cihazda kurulu olan \(copy.version) sürümünün üzerine kurulur; verileri silinmez.")
                        : String(localized: "Cihazdaki \(copy.version) sürümü güncellenir; verileri silinmez."),
                        "checkmark.circle", .secondary)
        }
        if copyPlace == .new {
            return Note(String(localized: "Cihazdaki kopyanın yanına ikinci bir uygulama olarak kurulur."),
                        "square.on.square", .secondary)
        }
        if let copy = otherCopy {
            if possibleInPlace != nil || signsForNotifications {
                return Note(String(localized: "Cihazdaki kopyanın yanına ikinci bir uygulama olarak kurulur."),
                            "square.on.square", .secondary)
            }
            return copy.isSideloaded
                ? Note(String(localized: "Cihazdaki kopya başka bir imzayla kurulu ve güncellenemez. Bu, yanına ikinci bir uygulama olarak kurulur."),
                       "square.on.square", .orange)
                : Note(String(localized: "Cihazdaki App Store sürümünün yanına ikinci bir uygulama olarak kurulur."),
                       "square.on.square", .secondary)
        }
        if installedApps != nil, replacedApp == nil {
            return Note(String(localized: "Bu cihazda kurulu değil; yeni kurulur."), "arrow.down.circle", .secondary)
        }
        return targetNote
    }

    @ViewBuilder private var outcomeLabel: some View {
        if isCheckingDevice, destination == .device, selectedDevice != nil, mode != .keepSignature, installedApps == nil {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Cihazdaki kopya denetleniyor…")
            }
            .foregroundStyle(.secondary)
        } else if let note = outcome {
            Label(note.text, systemImage: note.symbol)
                .foregroundStyle(note.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The most important thing to know about the chosen signing.
    private var signingNote: Note? {
        if isEncrypted && mode != .keepSignature {
            return Note(IPAError.encrypted.localizedDescription, "lock.fill", .orange)
        }
        switch mode {
        case .appleID:
            guard model.isSignedInWithAppleID else {
                return Note(String(localized: "Developer hesabı gerekmez: ücretsiz bir Apple ID yeterlidir. Preen sertifikayı ve profili sizin için oluşturur."),
                        "info.circle", .secondary)
            }
            if model.appleTeamIsFree ?? true {
                return Note(String(localized: "Ücretsiz hesapla imza 7 gün geçerlidir; Preen süresi dolmadan yeniler. Bundle ID'nin sonuna takım kimliği eklenir."),
                        "info.circle", .secondary)
            }
            return nil
        case .adhoc:
            return Note(String(localized: "Ad-hoc imzalı uygulamalar yalnızca imza denetimini atlayan cihazlarda (jailbreak, TrollStore) çalışır."),
                    "info.circle", .secondary)
        case .keepSignature:
            return Note(String(localized: "Uygulama olduğu gibi kurulur; bu cihaz için zaten imzalanmış olmalıdır."),
                    "info.circle", .secondary)
        case .certificate:
            break
        }
        if isDetectingPlatform || mode != .certificate { return nil }
        if !model.certificates.isEmpty && compatibleCertificates.isEmpty {
            return Note(String(localized: "Bu cihaz için \(profileOSName) profili içeren bir sertifika gerekir."),
                    "exclamationmark.triangle.fill", .orange)
        }
        if let cert = selectedCert {
            if cert.isExpired {
                return Note(String(localized: "Bu sertifikanın süresi dolmuş; imzalanan uygulama açılmaz."),
                        "xmark.octagon.fill", .red)
            }
            if !cert.hasProvisioningProfile {
                return Note(String(localized: "Bu sertifikanın provizyon profili yok; cihaza kurulum başarısız olur."),
                        "exclamationmark.triangle.fill", .orange)
            }
            if cert.isExpiringSoon {
                return Note(String(localized: "Sertifika \(cert.daysUntilExpiration) gün içinde dolacak."),
                        "clock.badge.exclamationmark", .orange)
            }
        }
        if compatibleCertificates.count < model.certificates.count {
            return Note(String(localized: "Yalnızca \(profileOSName) profili olan sertifikalar listeleniyor."),
                    "line.3.horizontal.decrease.circle", .secondary)
        }
        return nil
    }

    /// The most important thing to know about the target.
    private var targetNote: Note? {
        if isDetectingPlatform || destination == .file { return nil }
        if !connectedDevices.isEmpty && compatibleDevices.isEmpty, let appPlatform {
            return appPlatform == .tvos
                ? Note(String(localized: "Bu bir tvOS uygulaması; kurmak için bir Apple TV eşleştirin."),
                   "appletv", .orange)
                : Note(String(localized: "Bu bir iOS uygulaması; kurmak için bir iPhone veya iPad bağlayın."),
                   "iphone", .orange)
        }
        if let problem = systemProblem(on: selectedDevice) {
            return Note(problem, "exclamationmark.triangle.fill", .orange)
        }
        if appPlatform == nil, case .store = target {
            return Note(String(localized: "Platform önceden okunamadı; uyumluluk indirmeden sonra denetlenir."),
                    "info.circle", .secondary)
        }
        return nil
    }

    private enum CopyIssue { case refused, second }

    /// A copy on the device that needs a decision: iOS refuses to replace it,
    /// or another method would update it instead of adding a second app.
    private var installedCopyIssue: CopyIssue? {
        guard destination == .device, mode != .keepSignature, !removeExisting, !needsSigner else { return nil }
        if mode == .appleID, possibleInPlace != nil { return nil }
        let record = existingInstall(on: selectedDevice)
        if replacedApp != nil || (installedApps == nil && record?.bundleIdentifier == plannedBundleIdentifier) {
            return signsDifferently(from: record) ? .refused : nil
        }
        guard let record, record.mode != .keepSignature, canUseMethod(of: record),
              installedApps?.contains(where: { $0.bundleIdentifier == record.bundleIdentifier }) ?? true else { return nil }
        return .second
    }

    /// What to do about the copy of this app that is on the device already.
    @ViewBuilder private var installedCopySection: some View {
        let record = existingInstall(on: selectedDevice)
        switch installedCopyIssue {
        case .refused:
            copySection(symbol: "exclamationmark.triangle.fill", record: record, canRemove: true) {
                Text("\(target.name) bu cihazda başka bir imzayla kurulu (\(replacedApp?.applicationIdentifier ?? record?.certificateName ?? plannedBundleIdentifier)). iOS bu kopyanın üzerine farklı bir imzayla kurmaya izin vermez.")
            }
        case .second:
            copySection(symbol: "square.on.square", record: record, canRemove: false) {
                Text("\(target.name) bu cihazda başka bir imzayla kurulu (\(record?.bundleIdentifier ?? "")). Bu seçenekle ikinci bir kopya olarak kurulur.")
            }
        case nil:
            EmptyView()
        }
    }

    private func copySection(symbol: String, record: InstallRecord?, canRemove: Bool,
                             text: () -> Text) -> some View {
        Section {
            Label { text().fixedSize(horizontal: false, vertical: true) } icon: {
                Image(systemName: symbol).foregroundStyle(.orange)
            }
            if possibleInPlace != nil {
                LabeledContent {
                    Button("Verileri Koruyarak Güncelle") {
                        mode = .appleID
                        updatesInPlace = true
                    }
                } label: {
                    Text("Apple ID ile silmeden")
                    Text("Preen, cihazdaki kopyanın App ID'si için Apple'dan profil alır.")
                }
            }
            if let record, record.mode != .keepSignature, canUseMethod(of: record) {
                LabeledContent("Mevcut kopyayı güncellemek için") {
                    Button("Önceki Yöntemi Kullan") {
                        useMethod(of: record)
                        options.pushNotifications = record.options.pushNotifications
                    }
                }
            }
            if canRemove {
                LabeledContent("Ya da verilerini silerek") {
                    Button("Önce Mevcut Sürümü Kaldır") {
                        removeExisting = true
                        // The switch for keeping its data is there.
                        showsOptions = true
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            RemoteIcon(url: target.iconURL, symbol: target.iconSymbol, tintHex: target.tintHex, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name).font(.headline)
                Text(target.developerName).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Start

    private func start() {
        var request = InstallRequest(mode: mode, destination: destination,
                                     certificate: selectedCert, device: selectedDevice,
                                     removeExisting: removeExisting, keepsData: removeExisting && keepsData && signatureAllowsJIT,
                                     options: mode == .keepSignature ? .none : options)
        if !signsForNotifications { request.options.pushNotifications = nil }
        request.inPlace = inPlace
        request.findsInstalledCopy = mode == .appleID && inPlace == nil && installedApps == nil
        if destination == .device && signatureAllowsJIT {
            request.openWithJIT = openWithJIT
            model.setOpensWithJIT(openWithJIT, for: target.bundleIdentifier)
        }
        if destination == .file {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.ipaType]
            panel.canCreateDirectories = true
            let base = options.displayName.isEmpty ? target.name : options.displayName
            panel.nameFieldStringValue = "\(base)\(mode == .adhoc ? "-adhoc" : "")-signed.ipa"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            request.exportURL = url
        }
        if let device = request.device { lastDeviceUDID = device.udid }
        // Removing or updating the old copy and JIT were chosen for the first device only.
        let requests = [request] + chosenExtraDevices.map { device in
            var other = request
            other.device = device
            other.removeExisting = false
            other.openWithJIT = false
            other.inPlace = nil
            other.findsInstalledCopy = mode == .appleID
            return other
        }
        switch target {
        case .store(let app, let sourceName):
            guard let version = selectedVersion else { return }
            for request in requests {
                model.signAndInstall(app, version: version, request: request, sourceName: sourceName)
            }
        case .local(let app):
            for request in requests { model.installLibraryApp(app, request: request) }
        }
        dismiss()
    }
}
