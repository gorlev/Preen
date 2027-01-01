// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Looks for Apple TVs with the system's Bonjour API and hands what it finds to
/// the Rust backend, which iOS does not let browse by itself. Which of them is
/// a paired one is decided there.
@MainActor
final class NearbyServices: NSObject {
    static let shared = NearbyServices()

    /// Apple TVs in pairing mode, and paired ones. Also in Info.plist.
    nonisolated static let types = ["_remotepairing-manual-pairing._tcp.", "_remotepairing._tcp."]

    /// A service as the backend reads it.
    struct Service: Encodable, Equatable {
        struct Address: Encodable, Equatable {
            var ip: String
            var scope: UInt32
        }

        var type: String
        var name: String
        var port: Int
        var addresses: [Address]
        var txt: [String: String]
    }

    private let types: [String]
    private let handOver: ([Service]) -> Void
    private var browsers: [NetServiceBrowser] = []
    private var found: [NetService] = []
    /// What changed in their TXT records since they were resolved.
    private var texts: [ObjectIdentifier: Data] = [:]
    /// How many calls need the search.
    private var users = 0

    init(types: [String] = NearbyServices.types, handOver: @escaping ([Service]) -> Void = NearbyServices.passToBackend) {
        self.types = types
        self.handOver = handOver
    }

    func start() {
        users += 1
        guard users == 1 else { return }
        browsers = types.map { type in
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.searchForServices(ofType: type, inDomain: "local.")
            return browser
        }
    }

    /// What was found is forgotten: addresses are only good while looked at.
    func stop() {
        guard users > 0 else { return }
        users -= 1
        guard users == 0 else { return }
        browsers.forEach { $0.stop() }
        found.forEach(drop)
        (browsers, found, texts) = ([], [], [:])
        handOver([])
    }

    private func drop(_ service: NetService) {
        texts[ObjectIdentifier(service)] = nil
        service.delegate = nil
        service.stopMonitoring()
        service.stop()
    }

    private func report() {
        handOver(found.compactMap { Self.service($0, text: texts[ObjectIdentifier($0)]) })
    }

    private static func service(_ service: NetService, text record: Data?) -> Service? {
        let addresses = (service.addresses ?? []).compactMap(address)
        guard service.port > 0, !addresses.isEmpty else { return nil }
        return Service(type: service.type, name: service.name, port: service.port, addresses: addresses,
                       txt: text(record ?? service.txtRecordData() ?? Data()))
    }

    nonisolated static func text(_ record: Data) -> [String: String] {
        guard !record.isEmpty else { return [:] }
        return NetService.dictionary(fromTXTRecord: record).compactMapValues { String(data: $0, encoding: .utf8) }
    }

    /// Reads a `sockaddr`.
    nonisolated static func address(_ data: Data) -> Service.Address? {
        data.withUnsafeBytes { bytes -> Service.Address? in
            guard bytes.count >= MemoryLayout<sockaddr>.size else { return nil }
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            switch Int32(bytes.loadUnaligned(as: sockaddr.self).sa_family) {
            case AF_INET where bytes.count >= MemoryLayout<sockaddr_in>.size:
                var address = bytes.loadUnaligned(as: sockaddr_in.self).sin_addr
                guard inet_ntop(AF_INET, &address, &text, socklen_t(text.count)) != nil else { return nil }
                return Service.Address(ip: String(cString: text), scope: 0)
            case AF_INET6 where bytes.count >= MemoryLayout<sockaddr_in6>.size:
                let full = bytes.loadUnaligned(as: sockaddr_in6.self)
                var address = full.sin6_addr
                guard inet_ntop(AF_INET6, &address, &text, socklen_t(text.count)) != nil else { return nil }
                return Service.Address(ip: String(cString: text), scope: full.sin6_scope_id)
            default:
                return nil
            }
        }
    }

    nonisolated static func passToBackend(_ services: [Service]) {
        guard let data = try? JSONEncoder().encode(services), let json = String(data: data, encoding: .utf8) else { return }
        preen_string_free(preen_idevice_set_nearby_services(json))
    }
}

/// The run loop of the main thread calls these.
extension NearbyServices: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated {
            guard users > 0 else { return }
            found.append(service)
            service.delegate = self
            service.resolve(withTimeout: 10)
            service.startMonitoring()
        }
    }

    /// Before the user has answered the question about the local network.
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        MainActor.assumeIsolated {
            guard let index = browsers.firstIndex(where: { $0 === browser }) else { return }
            Task { [weak self, type = types[index]] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, browsers.contains(where: { $0 === browser }) else { return }
                browser.searchForServices(ofType: type, inDomain: "local.")
            }
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated {
            let isGone = { (known: NetService) in known.name == service.name && known.type == service.type }
            found.filter(isGone).forEach(drop)
            found.removeAll(where: isGone)
            report()
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { report() }
    }

    nonisolated func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        MainActor.assumeIsolated {
            guard found.contains(where: { $0 === sender }) else { return }
            texts[ObjectIdentifier(sender)] = data
            report()
        }
    }
}
