// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// The AltStore-compatible sources and the new versions found in them.
@MainActor @Observable
final class SourcesModel {
    struct Update: Equatable, Sendable {
        var app: StoreApp
        var version: AppVersion
        var source: Source
    }

    struct Listing: Identifiable, Equatable {
        var app: StoreApp
        var source: Source
        var id: StoreApp.ID { app.id }
    }

    /// A build of an app, by where it is downloaded.
    struct Build: Hashable {
        var bundleIdentifier: String
        var link: URL
    }

    /// How long a loaded source counts as current.
    private static let maximumAge: TimeInterval = 3 * 3_600
    private static let parallelLoads = 4

    private(set) var sources: [Source] = []
    /// Sources that could not be loaded, by address. Their old content, if
    /// there is any, stays in `sources`.
    private(set) var failures: [URL: String] = [:]
    private(set) var isLoading = false
    private(set) var updates: [ManagedApp.ID: Update] = [:]
    /// Every app of every source by name; one that several list comes once, but
    /// its build for Apple TV on its own.
    private(set) var listings: [Listing] = []
    /// Sources that send no notifications.
    private(set) var muted: [URL] = []
    /// What builds are for, by bundle id and address.
    private(set) var platforms: [String: [String: AppPlatform]] = [:]
    /// Builds that could not be read since Preen was started.
    private(set) var unanswered: Set<Build> = []
    /// iOS does not let Preen look for updates in the background.
    var isBackgroundRefreshOff = false

    @ObservationIgnored let root: URL
    @ObservationIgnored private let loader: SourceLoader
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private(set) var list = SourceList() {
        didSet {
            if muted != list.muted ?? [] { muted = list.muted ?? [] }
            if platforms != list.platforms ?? [:] { platforms = list.platforms ?? [:] }
        }
    }
    /// False until the file was read. It is locked before the first unlock
    /// after a restart, and must not be replaced by an empty list then.
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private var reloading: Task<Void, Never>?
    @ObservationIgnored private var asking: [Build: Task<Void, Never>] = [:]

    init(root: URL, session: URLSession = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.now = now
        loader = SourceLoader(session: session, cacheFolder: root.appending(path: "SourceCache", directoryHint: .isDirectory))
    }

    var addresses: [URL] {
        restore()
        return list.addresses
    }

    // MARK: Loading

    /// Shows what was stored, then reloads what is older than a few hours.
    func load() async {
        await showStored()
        await reload(olderThan: Self.maximumAge)
    }

    func reload() async { await reload(olderThan: 0) }

    /// Joins a reload that is running already.
    func reload(olderThan age: TimeInterval) async {
        if let reloading {
            await reloading.value
            return
        }
        restore()
        let old = Set(list.addresses(olderThan: age, at: now()))
        let urls = list.addresses.filter { old.contains($0) || source(at: $0) == nil }
        guard !urls.isEmpty else { return }
        isLoading = true
        let task = Task { await fetch(urls) }
        reloading = task
        await task.value
        reloading = nil
        isLoading = false
    }

    /// Ends a reload early; what has arrived stays.
    func stopReloading() { reloading?.cancel() }

    /// Shows the copies on disk of sources that are not loaded yet.
    func showStored() async {
        restore()
        let missing = list.addresses.filter { source(at: $0) == nil }
        guard !missing.isEmpty else { return }
        let loader = loader
        let stored = await Task.detached(priority: .userInitiated) {
            missing.compactMap { loader.cachedSource(for: $0) }
        }.value
        show(stored.filter { source(at: $0.sourceURL) == nil })
    }

    private func fetch(_ urls: [URL]) async {
        let loader = loader
        await withTaskGroup(of: (URL, Result<Source, Error>).self) { group in
            var waiting = urls[...]
            func startNext() {
                guard !Task.isCancelled, let url = waiting.popFirst() else { return }
                group.addTask {
                    do { return (url, .success(try await loader.fetch(url))) } catch { return (url, .failure(error)) }
                }
            }
            for _ in 0..<Self.parallelLoads { startNext() }
            while let (url, result) = await group.next() {
                finish(url, result)
                startNext()
            }
        }
        save()
    }

    private func finish(_ url: URL, _ result: Result<Source, Error>) {
        // The user may have removed it meanwhile.
        guard list.contains(url) else { return }
        switch result {
        case .success(let source):
            failures[url] = nil
            list.loadedAt[url.absoluteString] = now()
            list.checkedAt = now()
            show([source])
        case .failure(let error):
            // Stopped, which says nothing about the source.
            if Task.isCancelled { return }
            failures[url] = error.localizedDescription
        }
    }

    private func source(at url: URL) -> Source? { sources.first { $0.sourceURL == url } }

    /// Puts loaded sources in the order of the list. Ids stay, so that open
    /// pages do too.
    private func show(_ loaded: [Source]) {
        let fresh = loaded.map { $0.preservingIdentity(of: source(at: $0.sourceURL)) }
        sources = list.addresses.compactMap { url in fresh.first { $0.sourceURL == url } ?? source(at: url) }
        updateListings()
    }

    private func updateListings() {
        listings = Self.listings(of: sources) { platform(of: $0) == .tvos }
    }

    /// The source with the newest version speaks for an app; the first one
    /// when they agree. It may list several builds of the app.
    static func listings(of sources: [Source], isForAppleTV: (StoreApp) -> Bool = { _ in false }) -> [Listing] {
        struct Key: Hashable {
            var bundleIdentifier: String
            var isForAppleTV: Bool
        }
        func newest(_ builds: [Listing]) -> String {
            builds.compactMap(\.app.latest?.version).max { UpdateRules.isNewer($1, than: $0) } ?? ""
        }
        var best: [Key: [Listing]] = [:]
        for source in sources {
            let builds = Dictionary(grouping: source.apps.map { Listing(app: $0, source: source) }) {
                Key(bundleIdentifier: $0.app.bundleIdentifier, isForAppleTV: isForAppleTV($0.app))
            }
            for (key, builds) in builds {
                if let known = best[key], !UpdateRules.isNewer(newest(builds), than: newest(known)) { continue }
                best[key] = builds
            }
        }
        // The one for Apple TV comes second.
        let ordered = [false, true].flatMap { isForAppleTV in
            best.filter { $0.key.isForAppleTV == isForAppleTV }.flatMap(\.value)
        }
        return ordered.enumerated().sorted { a, b in
            let order = a.element.app.name.localizedStandardCompare(b.element.app.name)
            if order != .orderedSame { return order == .orderedAscending }
            let (first, second) = (a.element.app.bundleIdentifier, b.element.app.bundleIdentifier)
            return first == second ? a.offset < b.offset : first < second
        }.map(\.element)
    }

    // MARK: Changing the list

    /// Adds the source at a pasted address once it could be read.
    func add(_ address: String) async throws {
        guard let url = SourceAddress.parse(address) else { throw SourceAddressError.invalid }
        restore()
        guard !list.contains(url) else { throw SourceAddressError.duplicate }
        let source = try await loader.fetch(url)
        guard !list.contains(url) else { throw SourceAddressError.duplicate }
        var wasMuted = false
        if let same = sources.first(where: { $0.identifier == source.identifier }) {
            // The same source at a new address replaces one that is gone.
            guard failures[same.sourceURL] != nil else { throw SourceAddressError.duplicate }
            wasMuted = isMuted(same.sourceURL)
            remove(same.sourceURL)
        }
        list.add(url)
        list.mute(url, wasMuted)
        list.loadedAt[url.absoluteString] = now()
        failures[url] = nil
        show([source])
        save()
    }

    /// The listed source with a given address, as a link writes it.
    func source(at address: String) -> URL? {
        guard let url = SourceAddress.parse(address) else { return nil }
        return sources.first { SourceAddress.isSame($0.sourceURL, url) }?.sourceURL
    }

    func remove(_ url: URL) {
        restore()
        list.remove(url)
        failures = failures.filter { list.contains($0.key) }
        updates = updates.filter { list.contains($0.value.source.sourceURL) }
        show([])
        save()
    }

    /// The order the user gave them here; the Mac keeps its own.
    func order(_ urls: [URL]) {
        restore()
        list.order(urls)
        show([])
        save()
    }

    /// Adds the Mac's sources. One the user removed here stays removed.
    func merge(_ urls: [URL]) {
        restore()
        let old = list
        list.merge(urls)
        if list != old { save() }
    }

    /// Forgets the list, for when Preen's data is deleted.
    func removeEverything() {
        stopReloading()
        list = SourceList()
        (failures, updates, unanswered) = ([:], [:], [])
        show([])
        try? PhoneStore(root: root).remove(file)
    }

    // MARK: What a build is for

    /// What an entry is for, as far as it is known: its newest version that was
    /// looked at tells.
    func platform(of app: StoreApp) -> AppPlatform? {
        guard let known = platforms[app.bundleIdentifier] else { return nil }
        return app.versions.lazy.compactMap { known[$0.downloadURL.absoluteString] }.first
    }

    func platform(of app: StoreApp, version: AppVersion) -> AppPlatform? {
        platforms[app.bundleIdentifier]?[version.downloadURL.absoluteString] ?? platform(of: app)
    }

    /// Whether an entry with the bundle id of an installed app can be that app.
    /// While it is not known, only the entry the app came from can.
    func isForPhone(_ app: StoreApp, origin: AppOrigin?) -> Bool {
        platform(of: app).map { $0 == .ios } ?? (entry(of: origin)?.id == app.id)
    }

    /// Whether the answer may still come.
    func isAwaited(_ app: StoreApp) -> Bool {
        platform(of: app) == nil && build(of: app).map { !unanswered.contains($0) } == true
    }

    private func build(of app: StoreApp) -> Build? {
        app.latest.map { Build(bundleIdentifier: app.bundleIdentifier, link: $0.downloadURL) }
    }

    /// The entry an installed app came from, unless it could be one of several.
    private func entry(of origin: AppOrigin?) -> StoreApp? {
        guard let origin, let address = origin.sourceURL,
              let source = sources.first(where: { SourceAddress.isSame($0.sourceURL, address) }) else { return nil }
        let builds = source.apps.filter { $0.bundleIdentifier == origin.bundleIdentifier }
        let named = builds.filter { $0.name == origin.name }
        let found = named.isEmpty ? builds : named
        return found.count == 1 ? found[0] : nil
    }

    /// The entries of all sources with the bundle id of an installed app.
    func entries(like apps: [ManagedApp], origins: [AppOrigin]) -> [StoreApp] {
        var ids = Set<String>()
        for id in apps.filter({ !$0.isPreen }).map(\.record.bundleIdentifier) {
            ids.insert(id)
            let base = String(id.dropLast(11))
            if UpdateRules.isSameBundle(id, as: base) { ids.insert(base) }
            if let original = AppCopies.original(of: id) { ids.insert(original) }
            ids.formUnion(origins.filter { $0.installedBundleIdentifier == id }.map(\.bundleIdentifier))
        }
        return sources.flatMap { $0.apps.filter { ids.contains($0.bundleIdentifier) } }
    }

    /// Finds out what the newest versions of these entries are for and
    /// remembers it. Returns whether anything was not known. Ends at once when
    /// its task is cancelled.
    @discardableResult
    func identify(_ apps: [StoreApp], with metadata: @escaping @Sendable (URL) async -> IPAMetadata?) async -> Bool {
        restore()
        let unknown = apps.compactMap(build).filter { platforms[$0.bundleIdentifier]?[$0.link.absoluteString] == nil }
        var waiting = Array(Set(unknown))[...]
        guard !waiting.isEmpty else { return false }
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        var open = 0
        func askNext() {
            guard let build = waiting.popFirst() else { return }
            open += 1
            let task = ask(build, with: metadata)
            Task {
                await task.value
                answer.yield()
            }
        }
        for _ in 0..<Self.parallelLoads { askNext() }
        for await _ in answers {
            open -= 1
            askNext()
            if open == 0 { break }
        }
        return true
    }

    private func ask(_ build: Build, with metadata: @escaping @Sendable (URL) async -> IPAMetadata?) -> Task<Void, Never> {
        if let running = asking[build] { return running }
        let task = Task {
            let found = await metadata(build.link)
            asking[build] = nil
            if let platform = found.flatMap({ AppleTVRules.platform(of: $0.deviceFamilies) }) {
                note(platform, for: build.link, of: build.bundleIdentifier)
            } else if !unanswered.contains(build) {
                unanswered.insert(build)
            }
        }
        asking[build] = task
        return task
    }

    func note(_ platform: AppPlatform, for link: URL, of bundleIdentifier: String) {
        restore()
        unanswered.remove(Build(bundleIdentifier: bundleIdentifier, link: link))
        let known = platforms[bundleIdentifier] ?? [:]
        guard known[link.absoluteString] != platform else { return }
        let listed = Set(sources.flatMap { $0.apps.filter { $0.bundleIdentifier == bundleIdentifier } }
            .flatMap { $0.versions.map(\.downloadURL.absoluteString) })
        // The source may have been removed meanwhile.
        guard listed.contains(link.absoluteString) else { return }
        list.note(platform, for: link, of: bundleIdentifier, listed: listed)
        save()
        if platform == .tvos || known.values.contains(.tvos) { updateListings() }
    }

    // MARK: Updates

    /// Compares the installed apps with the sources, also those that only the
    /// Mac can sign, but not Preen, which the Mac installs.
    func findUpdates(for apps: [ManagedApp], origins: [AppOrigin], systemVersion: String) {
        var found: [ManagedApp.ID: Update] = [:]
        for app in apps where !app.isPreen {
            let origin = origins.first { $0.installedBundleIdentifier == app.record.bundleIdentifier }
            found[app.id] = update(for: app, origin: origin, systemVersion: systemVersion)
        }
        if found != updates { updates = found }
    }

    private func update(for app: ManagedApp, origin: AppOrigin?, systemVersion: String) -> Update? {
        guard let current = Self.installedVersion(of: app) else { return nil }
        return candidates(for: app, origin: origin).lazy.compactMap { source, entry -> Update? in
            UpdateRules.offeredVersion(
                among: entry.versions.filter { self.platform(of: entry, version: $0) != .tvos }, current: current, skipped: origin?.skippedVersion,
                ignoresUpdates: origin?.ignoresUpdates == true,
                installs: [.init(version: current, systemVersion: systemVersion,
                                 ignoresMinimumSystem: app.record.options.supportOlderOS)])
                .map { Update(app: entry, version: $0, source: source) }
        }.first
    }

    /// The entries of the sources that are this installed app. One that may be
    /// for Apple TV is none of them.
    func candidates(for app: ManagedApp, origin: AppOrigin?) -> [(source: Source, app: StoreApp)] {
        UpdateRules.candidates(in: sources, named: origin?.name) { entry in
            let isSame = origin.map { entry.bundleIdentifier == $0.bundleIdentifier }
                ?? (UpdateRules.isSameBundle(app.record.bundleIdentifier, as: entry.bundleIdentifier)
                    || AppCopies.isCopy(app.record.bundleIdentifier, of: entry.bundleIdentifier))
            return isSame && isForPhone(entry, origin: origin)
        } isOwn: { source in
            origin?.sourceURL.map { SourceAddress.isSame($0, source.sourceURL) } ?? false
        }
    }

    /// The later of what the record and the app itself say: sources often name
    /// versions in more detail than the app's Info.plist. A version number the
    /// user made up counts for nothing.
    nonisolated static func installedVersion(of app: ManagedApp) -> String? {
        let recorded = app.record.installedVersion
        guard app.record.options.bundleVersion.isEmpty, let own = app.version, !own.isEmpty else { return recorded }
        guard let recorded else { return own }
        return UpdateRules.isNewer(own, than: recorded) ? own : recorded
    }

    // MARK: What was announced

    func isMuted(_ url: URL) -> Bool { muted.contains { SourceAddress.isSame($0, url) } }

    /// Turns the notifications about new versions in one source off or on.
    func mute(_ url: URL, _ isOn: Bool) {
        restore()
        list.mute(url, isOn)
        save()
    }

    /// Notes these versions as announced and returns the ones that were not.
    func takeUnannounced(_ items: [UpdateAnnouncement.Item]) -> [UpdateAnnouncement.Item] {
        restore()
        let fresh = items.filter { !list.announced.contains($0.key) }
        guard !fresh.isEmpty else { return [] }
        list.markAnnounced(fresh.map(\.key))
        save()
        return fresh
    }

    func putBackUnannounced(_ items: [UpdateAnnouncement.Item]) {
        list.unmarkAnnounced(items.map(\.key))
        save()
    }

    // MARK: Storage

    private var file: URL { root.appending(path: SourceList.fileName) }

    private func restore() {
        guard !isRestored else { return }
        let store = PhoneStore(root: root)
        if store.exists(file) {
            guard let data = try? Data(contentsOf: file) else { return }
            list = (try? PhoneTransferCoding.decode(SourceList.self, from: data)) ?? SourceList()
        }
        isRestored = true
    }

    private func save() {
        guard isRestored, let data = try? PhoneTransferCoding.encode(list) else { return }
        try? PhoneStore(root: root).write(data, to: file)
    }

    #if DEBUG
    func show(sources: [Source], updates: [ManagedApp.ID: Update]) {
        list.merge(sources.map(\.sourceURL))
        (self.sources, self.updates) = (sources, updates)
        updateListings()
    }
    #endif
}
