// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The steps of an install that need neither this phone's services nor the
/// Apple ID; tests replace them.
struct InstallTools: Sendable {
    /// Writes what is behind an address to a file and reports how far it is:
    /// 0...1, or nil while the size is unknown.
    var download: @Sendable (_ from: URL, _ to: URL, _ progress: @escaping @Sendable (Double?) -> Void) async throws -> Void
    /// Blocking. Signs an .ipa into a new file.
    var sign: @Sendable (_ ipa: URL, _ output: URL, _ provision: AppProvision, _ options: SigningOptions) throws -> Void
    /// Reads the metadata behind a link without downloading the app. Nil when
    /// the server or the archive does not allow it.
    var metadata: @Sendable (_ link: URL) async -> IPAMetadata?
    var freeSpace: @Sendable () -> Int64?
    /// Whether the app behind a link has a VPN or another network extension.
    /// False also when that cannot be told.
    var hasNetworkExtension: @Sendable (_ link: URL) async -> Bool = { _ in false }
    /// For installs without Wi-Fi.
    var web = WebInstallTools.live

    static let live = InstallTools(
        download: { try await FileDownload(to: $1, progress: $2).run($0) },
        sign: { try PhoneSigner.sign($0, to: $1, with: $2, options: $3) },
        metadata: { await RemoteIPAInspector.shared.metadata(for: $0) },
        freeSpace: {
            try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
        },
        hasNetworkExtension: { await RemoteIPAInspector.shared.hasNetworkExtension($0) })
}

/// Signs with a certificate and its profile. The work happens in files
/// in the temporary folder.
enum PhoneSigner {
    static func sign(_ ipa: URL, to output: URL, with provision: AppProvision, options: SigningOptions) throws {
        let settings = ZsignSignOptions()
        settings.p12Path = provision.p12URL.path
        settings.password = provision.p12Password
        settings.provisionPath = provision.profileURL.path
        settings.bundleIdentifier = provision.bundleIdentifier
        settings.separatesData = AppCopies.isCopy(provision.bundleIdentifier)
        settings.extensionProvisionPaths = Dictionary(uniqueKeysWithValues: provision.extensions.map {
            ($0.bundleIdentifier, $0.fileURL.path)
        })
        // What the user chose here or on the Mac, except for what needs files there.
        settings.iconPath = options.iconURL?.path
        if !options.displayName.isEmpty { settings.displayName = options.displayName }
        if !options.bundleVersion.isEmpty { settings.bundleVersion = options.bundleVersion }
        settings.minimumOSVersion = options.supportOlderOS ? SigningOptions.olderOSVersion : nil
        settings.removeDeviceLimits = options.removeDeviceLimits
        settings.enableFileSharing = options.enableFileSharing
        settings.addsOpenScheme = true
        settings.removeExtensions = options.removeExtensions
        settings.plistEdits = options.plistOverrides.filter(\.isValid).map { change in
            ZsignPlistEdit(key: change.key.trimmingCharacters(in: .whitespacesAndNewlines),
                           value: change.kind == .remove ? nil : change.plistValue)
        }
        do {
            try ZsignBridge.signIPA(atPath: ipa.path, outputPath: output.path, options: settings, notes: nil)
        } catch {
            throw PhoneProblem(.signing, details: error.localizedDescription)
        }
    }
}
