// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The main screen: the apps in the chosen order and the most urgent fact.
struct HomePlan: Equatable {
    enum Entry: Identifiable, Equatable {
        case app(ManagedApp)
        /// Being installed for the first time.
        case new(IncomingApp)

        var name: String {
            switch self {
            case .app(let app): app.name
            case .new(let app): app.title
            }
        }

        var id: UUID {
            switch self {
            case .app(let app): app.id
            case .new(let app): app.id
            }
        }
    }

    /// What the headline says, the most urgent fact.
    enum Headline: Equatable {
        case expired([ManagedApp])
        /// `days` from today, at most 6.
        case closing([ManagedApp], days: Int, date: Date)
        case allOpen
        case noApps
    }

    /// Days ahead that the headline looks.
    private static let week = 7

    var entries: [Entry]
    var headline: Headline
    /// Whether an app that can be renewed here has run out or soon will.
    var isUrgent: Bool

    init(apps: [ManagedApp], installing: IncomingApp? = nil, sort: AppSort = .timeLeft, now: Date,
         calendar: Calendar = .current) {
        let sorted = RenewalRules.byUrgency(apps)
        let today = calendar.startOfDay(for: now)
        func left(_ app: ManagedApp) -> Int? { app.daysLeft(at: now, calendar: calendar) }

        entries = sort.sorted(apps).map(Entry.app)
        // An update shows on the app it replaces.
        if let installing, installing.replaces == nil { entries.append(.new(installing)) }

        isUrgent = sorted.contains { $0.isRenewable && left($0).map { $0 <= ExpiryReminders.leadDays[0] } ?? false }
        let expiredApps = sorted.filter { left($0).map { $0 < 0 } ?? false }
        if apps.isEmpty {
            headline = .noApps
        } else if !expiredApps.isEmpty {
            headline = .expired(expiredApps)
        } else if let first = sorted.first, let next = left(first), next < Self.week {
            headline = .closing(sorted.filter { left($0) == next }, days: next,
                                date: calendar.date(byAdding: .day, value: next, to: today) ?? now)
        } else {
            headline = .allOpen
        }
    }
}

extension HomePlan.Headline {
    var text: String {
        switch self {
        case .expired(let apps):
            apps.count == 1 ? String(localized: "\(apps[0].name) artık açılmıyor")
                : String(localized: "\(apps.count) uygulama artık açılmıyor")
        case .closing(let apps, days: 0, _):
            apps.count == 1 ? String(localized: "\(apps[0].name) bugün kapanacak")
                : String(localized: "\(apps.count) uygulama bugün kapanacak")
        case .closing(let apps, days: 1, _):
            apps.count == 1 ? String(localized: "\(apps[0].name) yarın kapanacak")
                : String(localized: "\(apps.count) uygulama yarın kapanacak")
        case .closing(let apps, _, let date):
            apps.count == 1 ? String(localized: "\(apps[0].name) \(DayText.inSentence(date)) kapanacak")
                : String(localized: "\(apps.count) uygulama \(DayText.inSentence(date)) kapanacak")
        case .allOpen: String(localized: "Bu hafta hepsi açık")
        case .noApps: String(localized: "Henüz uygulama yok")
        }
    }
}

/// Dates as the main screen and the app sheets write them.
enum DayText {
    /// The language of the texts, which may differ from the region's.
    static var locale: Locale {
        let language = Bundle.main.preferredLocalizations.first ?? "tr"
        return Locale.current.language.languageCode?.identifier == language ? .current : Locale(identifier: language)
    }

    /// Turkish writes the days in lowercase unless they are part of a date.
    static func inSentence(_ date: Date) -> String {
        let text = date.formatted(Date.FormatStyle(locale: locale).weekday(.wide))
        return locale.language.languageCode?.identifier == "tr" ? text.lowercased(with: locale) : text
    }

    /// "29 Aralık Salı 19.58"
    static func full(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).day().month(.wide).weekday(.wide).hour().minute())
    }

    /// For dates that may be more than a year away.
    static func withYear(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).day().month(.wide).year())
    }

    static func long(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).day().month(.wide).weekday(.wide))
    }
}
