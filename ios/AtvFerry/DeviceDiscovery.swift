import Foundation
import Network

struct DiscoveredAppleTV: Identifiable, Hashable {
    var id: String
    var name: String
    var serviceType: String
    var host: String?
    var port: UInt16?
    var endpointDescription: String
}

@MainActor
final class DeviceDiscovery: ObservableObject {
    @Published var devices: [DiscoveredAppleTV] = []
    @Published var isScanning = false
    @Published var lastError: String?

    private var browsers: [NWBrowser] = []
    private var resolvers: [NWConnection] = []

    private let serviceTypes = [
        "_remotepairing._tcp",
        "_remotepairing-manual-pairing._tcp",
        "_companion-link._tcp"
    ]

    func start() {
        stop()
        isScanning = true
        lastError = nil
        for type in serviceTypes {
            let descriptor = NWBrowser.Descriptor.bonjour(type: type, domain: "local.")
            let browser = NWBrowser(for: descriptor, using: .tcp)
            browser.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    if case .failed(let error) = state {
                        self?.lastError = error.localizedDescription
                    }
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    self?.ingest(results: results, serviceType: type)
                }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    func stop() {
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        resolvers.forEach { $0.cancel() }
        resolvers.removeAll()
        isScanning = false
    }

    private func ingest(results: Set<NWBrowser.Result>, serviceType: String) {
        for result in results {
            guard case let .service(name, type, domain, _) = result.endpoint else { continue }
            let id = "\(name).\(type).\(domain)"
            if devices.contains(where: { $0.id == id }) { continue }
            var device = DiscoveredAppleTV(
                id: id,
                name: name,
                serviceType: serviceType,
                host: nil,
                port: nil,
                endpointDescription: "\(name) · \(serviceType)"
            )
            devices.append(device)
            resolve(endpoint: result.endpoint, id: id)
        }
        devices.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func resolve(endpoint: NWEndpoint, id: String) {
        let connection = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                if let inner = connection.currentPath?.remoteEndpoint,
                   case let .hostPort(host, port) = inner {
                    Task { @MainActor in
                        if let index = self.devices.firstIndex(where: { $0.id == id }) {
                            self.devices[index].host = "\(host)"
                            self.devices[index].port = port.rawValue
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
}
