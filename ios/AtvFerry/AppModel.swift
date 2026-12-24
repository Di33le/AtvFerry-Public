import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var session = SessionStatus(signedIn: false, email: nil, firstName: nil, teamId: nil)
    @Published var email = KeychainStore.get("email") ?? ""
    @Published var password = ""
    @Published var anisetteURL = ""
    @Published var pairings: [PairingRecord] = []
    @Published var selectedPairing: PairingRecord?
    @Published var identity: DeviceIdentity?
    @Published var ipaURL: URL?
    @Published var ipaName: String?
    @Published var logs: [String] = []
    @Published var progress: Double = 0
    @Published var busy = false
    @Published var errorMessage: String?
    @Published var twoFactorRequest: TwoFactorRequest?
    @Published var twoFactorCode = ""
    @Published var pinPrompt = false
    @Published var pinCode = ""
    @Published var certChoices: [CertChoice] = []
    @Published var appleTVIP = UserDefaults.standard.string(forKey: "lastAppleTVIP") ?? ""
    @Published var openPorts: [UInt16] = []
    @Published var portPickerPresented = false
    @Published var statusLine = "Ready"

    let discovery = DeviceDiscovery()

    private var twoFactorContinuation: CheckedContinuation<CoreBridge.TwoFactorAction, Never>?
    private var pinContinuation: CheckedContinuation<String?, Never>?
    private var certContinuation: CheckedContinuation<String?, Never>?
    private var pendingError: String?

    init() {
        CoreBridge.shared.onLog = { [weak self] stage, progress, message in
            Task { @MainActor in
                self?.appendLog(stage: stage, progress: progress, message: message)
            }
        }
        CoreBridge.shared.onTwoFactor = { [weak self] request in
            await self?.askTwoFactor(request) ?? .cancel
        }
        CoreBridge.shared.onPin = { [weak self] in
            await self?.askPin()
        }
        CoreBridge.shared.onCertRevoke = { [weak self] certs in
            await self?.askCert(certs)
        }
        anisetteURL = CoreBridge.shared.defaultAnisetteURL()
        refreshSession()
        refreshPairings()
    }

    var sheetVisible: Bool {
        pinPrompt || twoFactorRequest != nil || !certChoices.isEmpty || portPickerPresented
    }

    func refreshSession() {
        do {
            try CoreBridge.shared.initialize()
            session = try CoreBridge.shared.sessionStatus()
            if let email = session.email {
                self.email = email
                KeychainStore.set(email, account: "email")
            }
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func refreshPairings() {
        do {
            pairings = try CoreBridge.shared.listPairings()
            if selectedPairing == nil {
                selectedPairing = pairings.first
            }
        } catch {
            reportError(error.localizedDescription)
        }
    }

    private func refreshSelectedPairing() {
        let selectedUDID = selectedPairing?.udid
        refreshPairings()
        if let selectedUDID {
            selectedPairing = pairings.first(where: { $0.udid == selectedUDID }) ?? selectedPairing
        }
    }

    func login() async {
        busy = true
        errorMessage = nil
        pendingError = nil
        logs.removeAll()
        progress = 0
        defer { busy = false }
        do {
            try await CoreBridge.shared.login(email: email, password: password, anisetteURL: anisetteURL)
            password = ""
            KeychainStore.set(email, account: "email")
            refreshSession()
            statusLine = "Signed in"
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func logout() {
        do {
            try CoreBridge.shared.logout()
            KeychainStore.delete("email")
            session = SessionStatus(signedIn: false, email: nil, firstName: nil, teamId: nil)
            password = ""
            statusLine = "Signed out"
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func submitTwoFactor() {
        let code = twoFactorCode.filter(\.isNumber)
        twoFactorContinuation?.resume(returning: .code(code))
        twoFactorContinuation = nil
        twoFactorRequest = nil
        twoFactorCode = ""
        flushPendingError()
    }

    func sendSMS(phoneId: UInt32) {
        twoFactorContinuation?.resume(returning: .sms(phoneId))
        twoFactorContinuation = nil
        twoFactorRequest = nil
        twoFactorCode = ""
        flushPendingError()
    }

    func cancelTwoFactor() {
        twoFactorContinuation?.resume(returning: .cancel)
        twoFactorContinuation = nil
        twoFactorRequest = nil
        flushPendingError()
    }

    func submitPin() {
        pinContinuation?.resume(returning: pinCode)
        pinContinuation = nil
        pinPrompt = false
        pinCode = ""
        flushPendingError()
    }

    func cancelPin() {
        pinContinuation?.resume(returning: nil)
        pinContinuation = nil
        pinPrompt = false
        flushPendingError()
    }

    func revokeCert(_ serial: String) {
        certContinuation?.resume(returning: serial)
        certContinuation = nil
        certChoices = []
        flushPendingError()
    }

    func cancelCert() {
        certContinuation?.resume(returning: nil)
        certContinuation = nil
        certChoices = []
        flushPendingError()
    }

    func persistAppleTVIP() {
        let ip = appleTVIP.trimmingCharacters(in: .whitespacesAndNewlines)
        appleTVIP = ip
        UserDefaults.standard.set(ip, forKey: "lastAppleTVIP")
    }

    func fillDetectedDevice(_ device: DiscoveredAppleTV) {
        if let host = device.host {
            appleTVIP = host
            persistAppleTVIP()
        }
        statusLine = "Using \(device.name) at \(device.addressLabel)"
        appendLog(stage: "bonjour", progress: -1, message: "Filled \(device.name) \(device.addressLabel)")
    }

    func scanPortsOnly() async {
        persistAppleTVIP()
        guard !appleTVIP.isEmpty else {
            reportError("Enter the Apple TV IP address.")
            return
        }
        busy = true
        errorMessage = nil
        logs.removeAll()
        progress = 0
        defer { busy = false }
        do {
            let ports = try await resolvePairingPorts(preferBonjour: true)
            openPorts = ports
            if ports.isEmpty {
                reportError("No open Remote Pairing ports found on \(appleTVIP). On the Apple TV, open Settings → Remotes and Devices → Remote App and Devices.")
            } else {
                statusLine = "Open ports: \(ports.map(String.init).joined(separator: ", "))"
                if ports.count > 1 {
                    portPickerPresented = true
                }
            }
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func findPortAndPair() async {
        persistAppleTVIP()
        guard !appleTVIP.isEmpty else {
            reportError("Enter the Apple TV IP address.")
            return
        }
        busy = true
        errorMessage = nil
        logs.removeAll()
        progress = 0
        defer { busy = false }
        do {
            let ports = try await resolvePairingPorts(preferBonjour: true)
            openPorts = ports
            guard let port = ports.first else {
                reportError("No open Remote Pairing port found on \(appleTVIP). On the Apple TV, open Settings → Remotes and Devices → Remote App and Devices.")
                return
            }
            if ports.count > 1 {
                portPickerPresented = true
                statusLine = "Choose the pairing port"
                return
            }
            try await pair(ip: appleTVIP, port: port, manual: true)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func pairSelectedPort(_ port: UInt16) async {
        portPickerPresented = false
        busy = true
        defer { busy = false }
        do {
            try await pair(ip: appleTVIP, port: port, manual: true)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func pair(ip: String, port: UInt16, manual: Bool) async throws {
        appendLog(stage: "pair", progress: 5, message: "Pairing with \(ip):\(String(port))")
        let record = try await CoreBridge.shared.pair(ip: ip, port: port, manual: manual)
        refreshPairings()
        selectedPairing = record
        appleTVIP = record.ip
        persistAppleTVIP()
        statusLine = "Paired with \(record.name)"
    }

    func forget(_ record: PairingRecord) {
        do {
            try CoreBridge.shared.forgetPairing(udid: record.udid)
            if selectedPairing?.udid == record.udid {
                selectedPairing = nil
                identity = nil
            }
            refreshPairings()
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func probeSelected() async {
        guard let pairing = selectedPairing else { return }
        busy = true
        defer { busy = false }
        do {
            let tunnelHint = await resolveTunnelHint(for: pairing)
            identity = try await CoreBridge.shared.probe(
                ip: pairing.ip,
                port: pairing.port,
                tunnelPort: tunnelHint,
                udid: pairing.udid
            )
            refreshSelectedPairing()
            statusLine = "Connected to \(identity?.name ?? pairing.name)"
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func pickIPA(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("AtvFerryIPAs", isDirectory: true)
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let dest = destDir.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            ipaURL = dest
            ipaName = url.lastPathComponent
            statusLine = "Selected \(url.lastPathComponent)"
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func install() async {
        guard session.signedIn else {
            reportError("Sign in with your Apple ID first.")
            return
        }
        guard let pairing = selectedPairing else {
            reportError("Pair with an Apple TV first.")
            return
        }
        guard let ipaURL else {
            reportError("Choose a tvOS .ipa file first.")
            return
        }
        busy = true
        errorMessage = nil
        logs.removeAll()
        progress = 0
        defer { busy = false }
        do {
            let tunnelHint = await resolveTunnelHint(for: pairing)
            try await CoreBridge.shared.signAndInstall(
                ipaPath: ipaURL.path,
                ip: pairing.ip,
                port: pairing.port,
                tunnelPort: tunnelHint,
                udid: pairing.udid
            )
            refreshSelectedPairing()
            statusLine = "Installed on \(pairing.name)"
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func reportError(_ message: String) {
        if sheetVisible {
            pendingError = message
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                self.flushPendingError()
            }
        } else {
            errorMessage = message
        }
    }

    func flushPendingError() {
        guard let pendingError else { return }
        if sheetVisible { return }
        errorMessage = pendingError
        self.pendingError = nil
    }

    private func resolveTunnelHint(for pairing: PairingRecord) async -> UInt16 {
        appendLog(
            stage: "tunnel",
            progress: 1,
            message: "Looking up _remotepairing._tcp for \(pairing.ip)"
        )
        if let found = await discovery.findTunnelPort(
            ip: pairing.ip,
            deviceName: pairing.name,
            udid: pairing.udid
        ) {
            appendLog(
                stage: "tunnel",
                progress: 3,
                message: "Found _remotepairing._tcp at \(found.host):\(String(found.port))"
            )
            return found.port
        }
        if let cached = pairing.tunnelPort, cached != 0 {
            appendLog(
                stage: "tunnel",
                progress: 3,
                message: "Bonjour did not find _remotepairing._tcp; using cached port \(String(cached))"
            )
            return cached
        }
        appendLog(
            stage: "tunnel",
            progress: 3,
            message: "Bonjour did not find _remotepairing._tcp; falling back to port scan"
        )
        return 0
    }

    private func resolvePairingPorts(preferBonjour: Bool) async throws -> [UInt16] {
        if preferBonjour, let port = discovery.pairingPort(forIPv4: appleTVIP) {
            appendLog(
                stage: "bonjour",
                progress: 100,
                message: "Bonjour already knows \(appleTVIP):\(String(port))"
            )
            return [port]
        }
        appendLog(stage: "scan", progress: 1, message: "Scanning pairing ports on \(appleTVIP)")
        return try await CoreBridge.shared.scanPairingPorts(ip: appleTVIP)
    }

    private func appendLog(stage: String, progress: Int, message: String) {
        logs.append("[\(stage)] \(message)")
        if progress >= 0 {
            self.progress = Double(progress) / 100.0
        }
        statusLine = message
    }

    private func askTwoFactor(_ request: TwoFactorRequest) async -> CoreBridge.TwoFactorAction {
        await withCheckedContinuation { continuation in
            twoFactorRequest = request
            twoFactorContinuation = continuation
        }
    }

    private func askPin() async -> String? {
        await withCheckedContinuation { continuation in
            pinPrompt = true
            pinContinuation = continuation
        }
    }

    private func askCert(_ certs: [CertChoice]) async -> String? {
        await withCheckedContinuation { continuation in
            certChoices = certs
            certContinuation = continuation
        }
    }
}

extension UTType {
    static var ipa: UTType {
        UTType(filenameExtension: "ipa") ?? .data
    }
}

enum AddressFormat {
    static func hostPort(ip: String, port: UInt16) -> String {
        "\(ip):\(String(port))"
    }
}
