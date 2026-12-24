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

    nonisolated private static func ipv4TCP() -> NWParameters {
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
