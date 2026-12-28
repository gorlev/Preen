// SPDX-License-Identifier: GPL-3.0-or-later
import AppIntents
import Foundation

/// The two signing paths a shortcut can choose.
enum IntentSigningMethod: String, AppEnum {
    case appleID
    case certificate

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "İmzalama Yöntemi"
    static let caseDisplayRepresentations: [IntentSigningMethod: DisplayRepresentation] = [
        .appleID: DisplayRepresentation(title: "Apple ID", image: .init(systemName: "person.crop.circle")),
        .certificate: DisplayRepresentation(title: "Sertifika", image: .init(systemName: "checkmark.seal"))
    ]
}

/// "IPA Kur": imports an .ipa into the Library and queues its install with
/// the same choices the install sheet starts with.
struct InstallIPAIntent: AppIntent {
    static let title: LocalizedStringResource = "IPA Kur"
    static let description = IntentDescription("IPA dosyasını Preen kütüphanesine ekler ve bağlı bir cihaza kurulmak üzere sıraya alır. Cihaz ve imzalama yöntemi seçilmezse kurulum penceresindeki varsayılanlar kullanılır.")

    @Parameter(title: "IPA dosyası", supportedTypeIdentifiers: ["com.apple.itunes.ipa", "public.data"])
    var file: IntentFile

    @Parameter(title: "Cihaz")
    var device: DeviceEntity?

    @Parameter(title: "İmzalama yöntemi")
    var method: IntentSigningMethod?

    @Parameter(title: "Kurulumun bitmesini bekle", default: false)
    var waitForCompletion: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$file) dosyasını kur") {
            \.$device
            \.$method
            \.$waitForCompletion
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let model = AppModel.shared
        let app = try await importFile(into: model)
        let platform = await model.platform(of: app)
        let target = try await chooseDevice(model: model, platform: platform)
        var request = try chooseSigning(model: model, app: app, device: target)
        request.options = InstallHistory.options(
            from: model.lastInstall(of: app.bundleIdentifier, on: target.udid), installing: app.version)

        UserDefaults.standard.set(target.udid, forKey: Self.lastDeviceKey)
        let job = model.installLibraryApp(app, request: request)
        guard waitForCompletion else {
            return .result(value: String(localized: "\(app.name), \(target.name) cihazına kurulmak üzere sıraya alındı."))
        }

        while !job.isFinished {
            try await Task.sleep(for: .milliseconds(500))
        }
        switch job.stage {
        case .done:
            return .result(value: String(localized: "\(app.name), \(target.name) cihazına kuruldu."))
        case .cancelled:
            throw PreenIntentError.jobCancelled
        default:
            throw PreenIntentError.jobFailed(job.message)
        }
    }

    /// The install sheet remembers the last device under this key.
    private static let lastDeviceKey = "preen.lastDeviceUDID"

    /// Adds the file to the Library, the same way as File > Import IPA.
    @MainActor
    private func importFile(into model: AppModel) async throws -> LibraryApp {
        if let url = file.fileURL {
            do { return try await model.importIPA(from: url) } catch {
                throw PreenIntentError.importFailed(error.localizedDescription)
            }
        }
        // Files handed over without a location (for example from another
        // action) only come as data: write them out for the import.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Preen-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = file.filename.lowercased().hasSuffix(".ipa") ? file.filename : "\(file.filename).ipa"
        let url = folder.appendingPathComponent(DownloadManager.safeFileName(name))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try file.data.write(to: url)
        } catch {
            throw PreenIntentError.unreadableFile
        }
        do { return try await model.importIPA(from: url) } catch {
            throw PreenIntentError.importFailed(error.localizedDescription)
        }
    }

    /// The chosen device, or like the install sheet: the last used device if
    /// it can run the app, otherwise the first one that can.
    @MainActor
    private func chooseDevice(model: AppModel, platform: AppPlatform?) async throws -> Device {
        let connected = await model.devicesForIntents()
        if let device {
            guard let match = connected.first(where: { $0.intentID == device.id }) else {
                throw PreenIntentError.deviceNotConnected(device.name)
            }
            if let platform, !platform.supports(match.kind) {
                throw PreenIntentError.noCompatibleDevice(platform)
            }
            return match
        }
        guard !connected.isEmpty else { throw PreenIntentError.noConnectedDevice }
        let compatible = connected.filter { platform?.supports($0.kind) ?? true }
        let lastUDID = UserDefaults.standard.string(forKey: Self.lastDeviceKey)
        guard let chosen = compatible.first(where: { $0.udid == lastUDID }) ?? compatible.first else {
            throw PreenIntentError.noCompatibleDevice(platform ?? .ios)
        }
        return chosen
    }

    /// The way the app was signed on this device before; for a first install,
    /// Apple ID when signed in, otherwise the default certificate if its
    /// profile fits the device, otherwise the first certificate that fits.
    @MainActor
    private func chooseSigning(model: AppModel, app: LibraryApp, device: Device) throws -> InstallRequest {
        let last = model.lastInstall(of: app.bundleIdentifier, on: device.udid)
        let mode: SigningMode
        switch method {
        case .appleID?:
            guard model.isSignedInWithAppleID else { throw PreenIntentError.notSignedIn }
            mode = .appleID
        case .certificate?:
            mode = .certificate
        case nil:
            if last?.mode == .certificate, model.certificates.contains(where: { $0.id == last?.certificateID }) {
                mode = .certificate
            } else if model.isSignedInWithAppleID {
                mode = .appleID
            } else if !model.certificates.isEmpty {
                mode = .certificate
            } else {
                throw PreenIntentError.noSigningMethod
            }
        }
        guard mode == .certificate else {
            return InstallRequest(mode: .appleID, destination: .device, device: device, findsInstalledCopy: true)
        }
        let compatible = model.certificates.filter { $0.supports(device.kind) }
        guard let certificate = compatible.first(where: { $0.id == last?.certificateID && !$0.isExpired })
                ?? compatible.first(where: { $0.id == model.defaultCertificate?.id })
                ?? compatible.first else {
            throw PreenIntentError.noCertificate(device.kind == .appletv ? "tvOS" : "iOS")
        }
        return InstallRequest(mode: .certificate, destination: .device,
                              certificate: certificate, device: device)
    }
}
