import Foundation
import Network

struct DiscoveredAppleTV: Identifiable, Hashable {
    var id: String
    var name: String
    var host: String?
    var port: UInt16?

    var addressLabel: String {
        guard let host, let port else { return "Resolving address…" }
        return "\(host):\(String(port))"
    }
}

@MainActor
final class DeviceDiscovery: ObservableObject {
    @Published var devices: [DiscoveredAppleTV] = []
    @Published var isScanning = false
    @Published var lastError: String?

    private var browser: NWBrowser?
    private var resolvers: [NWConnection] = []
    private var tunnelLookup: TunnelServiceLookup?

    func start() {
        stop()
        isScanning = true
        lastError = nil
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: "_remotepairing-manual-pairing._tcp",
            domain: "local."
        )
        let browser = NWBrowser(for: descriptor, using: Self.ipv4TCP())
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                if case .failed(let error) = state {
                    self?.lastError = error.localizedDescription
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.ingest(results: results)
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        resolvers.forEach { $0.cancel() }
        resolvers.removeAll()
        isScanning = false
    }

    func pairingPort(forIPv4 ip: String) -> UInt16? {
        let needle = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        return devices.first(where: { $0.host == needle })?.port
    }

    /// Silent `_remotepairing._tcp` lookup used before opening the CoreDevice tunnel.
    /// Results stay out of the Apple TV tab list.
    func findTunnelPort(
        ip: String,
        deviceName: String?,
        udid: String?,
        timeout: TimeInterval = 2.5
    ) async -> (host: String, port: UInt16)? {
        let targetIP = Self.stripScope(ip.trimmingCharacters(in: .whitespacesAndNewlines))
        let targetName = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetUDID = udid?.trimmingCharacters(in: .whitespacesAndNewlines)

        return await withCheckedContinuation { continuation in
            let lookup = TunnelServiceLookup(
                targetIP: targetIP,
                targetName: targetName,
                targetUDID: targetUDID,
                timeout: timeout
            ) { [weak self] match in
                self?.tunnelLookup = nil
                continuation.resume(returning: match)
            }
            tunnelLookup = lookup
            lookup.start()
        }
    }

    private func ingest(results: Set<NWBrowser.Result>) {
        for result in results {
            guard case let .service(name, type, domain, _) = result.endpoint else { continue }
            let id = "\(name).\(type).\(domain)"
            if devices.contains(where: { $0.id == id }) { continue }
            devices.append(DiscoveredAppleTV(id: id, name: name, host: nil, port: nil))
            resolve(endpoint: result.endpoint, id: id)
        }
        devices.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func resolve(endpoint: NWEndpoint, id: String) {
        let connection = NWConnection(to: endpoint, using: Self.ipv4TCP())
        connection.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                if let inner = connection.currentPath?.remoteEndpoint,
                   case let .hostPort(host, port) = inner {
                    let resolved = Self.preferredHost(host)
                    let resolvedPort = port.rawValue
                    Task { @MainActor in
                        guard let self else { return }
                        if let index = self.devices.firstIndex(where: { $0.id == id }) {
                            self.devices[index].host = resolved
                            self.devices[index].port = resolvedPort
                        }
                    }
                }
                connection.cancel()
            } else if case .failed = state {
                connection.cancel()
            }
        }
        connection.start(queue: .main)
        resolvers.append(connection)
    }

    nonisolated static func ipv4TCP() -> NWParameters {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        return parameters
    }

    nonisolated static func preferredHost(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address):
            return stripScope("\(address)")
        case .ipv6(let address):
            return stripScope("\(address)")
        case .name(let name, _):
            return name
        @unknown default:
            return stripScope("\(host)")
        }
    }

    nonisolated static func stripScope(_ host: String) -> String {
        host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? host
    }
}

private final class TunnelServiceLookup {
    private let targetIP: String
    private let targetName: String?
    private let targetUDID: String?
    private let timeout: TimeInterval
    private let completion: ((host: String, port: UInt16)?) -> Void

    private var browser: NWBrowser?
    private var resolvers: [NWConnection] = []
    private var matches: [(host: String, port: UInt16, score: Int)] = []
    private var finished = false

    init(
        targetIP: String,
        targetName: String?,
        targetUDID: String?,
        timeout: TimeInterval,
        completion: @escaping ((host: String, port: UInt16)?) -> Void
    ) {
        self.targetIP = targetIP
        self.targetName = targetName
        self.targetUDID = targetUDID
        self.timeout = timeout
        self.completion = completion
    }

    func start() {
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_remotepairing._tcp", domain: "local.")
        let browser = NWBrowser(for: descriptor, using: DeviceDiscovery.ipv4TCP())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.ingest(results: results)
        }
        browser.start(queue: .main)
        self.browser = browser
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish()
        }
    }

    private func ingest(results: Set<NWBrowser.Result>) {
        for result in results {
            guard case let .service(name, _, _, _) = result.endpoint else { continue }
            resolve(endpoint: result.endpoint, name: name, metadata: result.metadata)
        }
    }

    private func resolve(endpoint: NWEndpoint, name: String, metadata: NWBrowser.Result.Metadata) {
        let connection = NWConnection(to: endpoint, using: DeviceDiscovery.ipv4TCP())
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                if let inner = connection.currentPath?.remoteEndpoint,
                   case let .hostPort(host, port) = inner {
                    let resolved = DeviceDiscovery.preferredHost(host)
                    if let score = self.score(host: resolved, name: name, metadata: metadata) {
                        self.matches.append((resolved, port.rawValue, score))
                    }
                }
                connection.cancel()
            } else if case .failed = state {
                connection.cancel()
            }
        }
        connection.start(queue: .main)
        resolvers.append(connection)
    }

    private func score(host: String, name: String, metadata: NWBrowser.Result.Metadata) -> Int? {
        let resolved = DeviceDiscovery.stripScope(host)
        if !targetIP.isEmpty, resolved == targetIP {
            return resolved.contains(":") ? 2 : 3
        }
        if let targetName, !targetName.isEmpty,
           name.compare(targetName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return 1
        }
        if let targetUDID, !targetUDID.isEmpty, metadataContains(metadata, needle: targetUDID) {
            return 1
        }
        return nil
    }

    private func metadataContains(_ metadata: NWBrowser.Result.Metadata, needle: String) -> Bool {
        guard case let .bonjour(record) = metadata else { return false }
        let lowered = needle.lowercased()
        if record.dictionary.values.contains(where: { $0.lowercased().contains(lowered) }) {
            return true
        }
        return false
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        browser?.cancel()
        browser = nil
        resolvers.forEach { $0.cancel() }
        resolvers.removeAll()
        let best = matches.max(by: { $0.score < $1.score })
        completion(best.map { ($0.host, $0.port) })
    }
}
