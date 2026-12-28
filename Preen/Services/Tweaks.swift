// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A tweak that is ready to be added to an app.
struct PreparedTweak: Equatable {
    /// The packages to inject, dependencies first.
    var files: [URL]
    var plan: TweakPlan
    var targets: TweakTargets
}

extension SigningOptions {
    /// These options with more tweaks. Packages from a repository are named
    /// `package_version_architecture.deb`; one that is there in another version
    /// is replaced, since an app cannot hold both.
    func addingTweaks(_ files: [URL]) -> SigningOptions {
        func package(_ url: URL) -> String {
            let name = url.lastPathComponent
            return url.pathExtension == "deb" ? String(name.prefix { $0 != "_" }) : name
        }
        let added = Set(files.map(package))
        var copy = self
        copy.injections = injections.filter { !added.contains(package($0)) } + files
        return copy
    }
}

/// Tweak repositories: adding, refreshing and preparing tweaks.
extension AppModel {
    private static let tweakRepoURLsKey = "preen.tweakRepoURLs"

    var persistedTweakRepoURLs: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.tweakRepoURLsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.tweakRepoURLsKey) }
    }

    /// Shows the cached copies of the added repositories.
    func loadCachedTweakRepos() async {
        for url in persistedTweakRepoURLs.compactMap(URL.init(string:))
        where !tweakRepos.contains(where: { $0.url == url }) {
            if let repo = await Task.detached(operation: { TweakRepoLoader().cached(url) }).value { store(repo) }
        }
    }

    @discardableResult
    func addTweakRepo(_ address: URL) async throws -> TweakRepo {
        let repo = try await Task.detached { try await TweakRepoLoader().load(address).repo }.value
        store(repo)
        if !persistedTweakRepoURLs.contains(repo.url.absoluteString) {
            persistedTweakRepoURLs.append(repo.url.absoluteString)
        }
        return repo
    }

    func removeTweakRepo(_ repo: TweakRepo) {
        tweakRepos.removeAll { $0.url == repo.url }
        persistedTweakRepoURLs.removeAll { $0 == repo.url.absoluteString }
        TweakRepoLoader().removeCache(for: repo.url)
    }

    /// Reloads every repository; one that cannot be reached keeps its content.
    func refreshTweakRepos() async {
        guard !isRefreshingTweaks else { return }
        isRefreshingTweaks = true
        defer { isRefreshingTweaks = false }
        var problem: String?
        for text in persistedTweakRepoURLs {
            guard let url = URL(string: text) else { continue }
            let result = await Task.detached { () -> TweakRepo? in
                guard let loaded = try? await TweakRepoLoader().load(url), loaded.isFresh else { return nil }
                return loaded.repo
            }.value
            // It may have been removed while it was loading.
            guard persistedTweakRepoURLs.contains(text) else { continue }
            if let result {
                store(result)
            } else if problem == nil {
                let name = tweakRepos.first { $0.url == url }?.name ?? url.host ?? text
                problem = String(localized: "\(name) yenilenemedi.")
            }
        }
        lastTweakError = problem
    }

    private func store(_ repo: TweakRepo) {
        if let index = tweakRepos.firstIndex(where: { $0.url == repo.url }) {
            tweakRepos[index] = repo
        } else {
            tweakRepos.append(repo)
        }
    }

    /// Downloads a tweak with what it depends on and reads which apps it is for.
    func prepare(_ tweak: TweakPackage, from repo: TweakRepo) async throws -> PreparedTweak {
        let plan = TweakPlan.make(for: tweak, in: repo, others: tweakRepos)
        return try await Task.detached(priority: .userInitiated) {
            let store = TweakStore()
            var files: [URL] = []
            for package in plan.packages {
                files.append(try await store.file(for: package))
            }
            let targets = files.last.map(TweakStore.targets) ?? TweakTargets(bundleIdentifiers: [])
            return PreparedTweak(files: files, plan: plan, targets: targets)
        }.value
    }
}
