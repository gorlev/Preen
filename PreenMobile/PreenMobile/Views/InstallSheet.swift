// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Before an app is installed: what there is to know, and one button. With a
/// free Apple ID and no place left it asks which app should go instead.
struct InstallSheet: View {
    let app: IncomingApp
    let install: () -> Void
    let close: () -> Void
    @Environment(PhoneModel.self) private var model

    /// The installed app this one takes the place of.
    private var installed: ManagedApp? { app.replaces.flatMap { id in model.apps.first { $0.id == id } } }

    var body: some View {
        if app.replaces == nil, app.blocker == nil, let places, places.isFull {
            FullPlaces(app: app, places: places, close: close)
        } else {
            FittedSheet(icon: AppIcon(incoming: app, model: model, size: 92), close: close) {
                if installed == nil { newText } else if app.blocker != nil { blockedText } else { updateText }
                if let problem = app.blocker ?? model.installProblem {
                    // Trying again asks for the sign-in by itself.
                    ProblemNote(problem: problem, hides: [.signIn])
                        .font(.subheadline)
                        .foregroundStyle(Color.warn)
                        .padding(.top, 14)
                } else if model.lacksVPN(app) {
                    Text(PhoneProblem(.vpnNeedsPaidAccount).message)
                        .font(.subheadline)
                        .foregroundStyle(Color.warn)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                } else if model.mayNotOpen(app), let minimum = app.minOSVersion {
                    Text("iOS \(minimum) için yapılmış bir sürüm. Bu iPhone'da açılmayabilir.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                }
                if app.blocker == nil, model.installsFromWeb(app) {
                    Text("Wi-Fi olmadığı için iOS sizden onay ister. Bunun için uygulamanın adı, kimliği ve sürümü getpreen.app'e gönderilir.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                }
            } actions: {
                if app.blocker == nil {
                    Button(action: install) {
                        if model.installProblem != nil {
                            Text("Yeniden Dene")
                        } else if goesBack {
                            Text("Bu Sürüme Dön")
                        } else if installed != nil {
                            Text("Güncelle")
                        } else {
                            Text("İmzala ve Kur")
                        }
                    }
                    .buttonStyle(MainButtonStyle())
                    .disabled(model.isBusy)
                }
                if let installed {
                    // An update opened from the app itself: its page has the rest.
                    if app.requested == installed.id {
                        SkipVersionButton(app: installed, version: app.version, close: close)
                    } else {
                        otherActions(installed)
                    }
                }
            }
        }
    }

    /// Only a free Apple ID has a limit.
    private var places: AppPlaces? { certificate == nil ? model.places : nil }

    private var certificate: PhoneCertificate? { model.certificate(for: app.signer) }

    // MARK: A new version

    /// Another identity may be able to install it.
    @ViewBuilder private var blockedText: some View {
        SheetText(title: Text(verbatim: "\(app.title) \(app.version)"))
        if app.refusal == nil { SignerRow(app: app).padding(.top, 14) }
        // Next to the installed one nothing is in its way.
        if CopyRow.isShown(for: app, in: model) { CopyRow(app: app) }
        // One of them may lift what is in the way.
        if app.refusal == nil, app.limit != nil { OptionsRow(app: app) }
    }

    private var goesBack: Bool { installed?.goesBack(to: app.version) == true }

    private var dataText: Text {
        if app.preen != nil {
            return Text("Kurulurken Preen kapanır. Birkaç saniye sonra yeniden açın. Ayarlarınız ve uygulama listeniz yerinde kalır.")
        }
        guard let version = installed?.version else { return Text("Verileriniz yerinde kalır.") }
        return goesBack ? Text("Sizdeki sürüm \(version). Verileriniz silinmez ama eski sürüm onları okuyamayabilir.")
            : Text("Sizdeki sürüm \(version). Verileriniz yerinde kalır.")
    }

    @ViewBuilder private var updateText: some View {
        SheetText(title: Text(verbatim: "\(app.title) \(app.version)"), text: dataText)
        if let changes = app.changes?.trimmingCharacters(in: .whitespacesAndNewlines), !changes.isEmpty {
            Text(verbatim: changes)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 14)
        }
        VStack(spacing: 0) {
            if SignerRow.isShown(for: app, in: model) {
                SignerRow(app: app)
                if app.preen == nil { Divider() }
            }
            if CopyRow.isShown(for: app, in: model) {
                CopyRow(app: app)
                Divider()
            }
            if app.preen == nil { OptionsRow(app: app) }
        }
        .padding(.top, 14)
    }

    /// Whoever does not want the new version can still renew the old one.
    private func otherActions(_ installed: ManagedApp) -> some View {
        HStack(spacing: 12) {
            if installed.isRenewable {
                Button("Yalnızca Yenile") {
                    close()
                    Task { await model.renew(only: installed.id) }
                }
                .buttonStyle(TextButtonStyle())
                .disabled(model.isBusy)
            }
            // After a removal that makes room for this app, it can be installed.
            RemoveButton(app: installed) { if app.conflict == nil { close() } }
        }
    }

    // MARK: A new app

    @ViewBuilder private var newText: some View {
        SheetText(title: Text(verbatim: app.title))
        VStack(spacing: 0) {
            FactRow(title: "Sürüm", value: app.version)
            if SignerRow.isShown(for: app, in: model) {
                Divider()
                SignerRow(app: app)
            }
            if let certificate {
                Divider()
                FactRow(title: "Bitiş tarihi", value: DayText.withYear(certificate.expiresAt))
            } else if let lifetime {
                Divider()
                FactRow(title: "Açık kalacağı süre", value: lifetime)
            }
            if let places {
                Divider()
                FactRow(title: "Uygulama yeri", value: place(in: places))
            }
            if let size = app.sizeBytes, size > 0, places == nil {
                Divider()
                FactRow(title: "Boyut", value: size.formatted(.byteCount(style: .file).locale(DayText.locale)))
            }
            if CopyRow.isShown(for: app, in: model) {
                Divider()
                CopyRow(app: app)
            }
            if app.refusal == nil {
                Divider()
                OptionsRow(app: app)
            }
        }
        .padding(.top, 14)
    }

    private var lifetime: String? {
        guard model.account != nil else { return nil }
        return model.places == nil ? String(localized: "En fazla 1 yıl") : String(localized: "7 gün")
    }

    private func place(in places: AppPlaces) -> String {
        switch places.used + 1 {
        case places.limit: String(localized: "\(places.limit) yerden sonuncusu")
        case 1: String(localized: "\(places.limit) yerden ilki")
        // The limit is three, so this is the one in the middle.
        default: String(localized: "\(places.limit) yerden ikincisi")
        }
    }
}

/// A free Apple ID keeps three apps open: which one makes room?
private struct FullPlaces: View {
    let app: IncomingApp
    let places: AppPlaces
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Those that take one of the places.
    private var appleApps: [ManagedApp] { model.renewableApps.filter { $0.record.mode == .appleID } }

    var body: some View {
        FittedSheet(alignment: .leading, close: close) {
            SheetText(title: Text("Üç yer de dolu"),
                      text: Text("Ücretsiz Apple ID ile aynı anda üç uygulama açık kalabilir. Birini kaldırırsanız içindeki veriler de silinir."))
                .padding(.trailing, 36)
            SignerRow(app: app).padding(.top, 14)
            // Updating the one that is there needs no place.
            if CopyRow.isShown(for: app, in: model) { CopyRow(app: app) }
            VStack(spacing: 8) {
                ForEach(appleApps) { app in
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
                    layout {
                        HStack(spacing: 14) {
                            AppIcon(app: app, model: model, size: 44)
                            Text(verbatim: app.name).font(.body.weight(.medium)).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        RemoveButton(app: app, isPill: true) {}
                    }
                    .frame(minHeight: 56)
                }
            }
            .padding(.top, 14)
            if places.used > appleApps.count {
                Text("Başka yolla kurduğunuz uygulamalar da sayılır. Onları Ana Ekran'dan silebilirsiniz.")
                    .font(.footnote)
                    .foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            if let problem = model.installProblem, problem.kind != .noPlace {
                ProblemNote(problem: problem).font(.subheadline).foregroundStyle(Color.warn).padding(.top, 8)
            }
        } actions: {
            if model.isBusy { ProgressView() }
        }
    }
}

/// Why a file could not be opened or an app not be removed.
struct ProblemSheet: View {
    let problem: PhoneProblem
    let close: () -> Void

    /// What failed is gone with its sheet, so it cannot be repeated from here.
    private var action: ProblemAction? { problem.action == .tryAgain ? nil : problem.action }

    var body: some View {
        FittedSheet(alignment: .leading, close: close) {
            SheetText(title: problem.kind == .webInstallUnconfirmed ? Text("Kurulumu iOS tamamlıyor") : Text("Bir sorun oldu"), text: Text(problem.message))
                .padding(.trailing, 36)
            if let details = problem.technicalText { TechnicalDetails(text: details, problem: problem).padding(.top, 8) }
        } actions: {
            if let action {
                ProblemButton(action: action).buttonStyle(MainButtonStyle())
                Button("Tamam", action: close).buttonStyle(TextButtonStyle(color: .muted))
            } else {
                Button("Tamam", action: close).buttonStyle(MainButtonStyle(isQuiet: true))
            }
        }
    }
}
