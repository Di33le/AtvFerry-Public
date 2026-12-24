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
    @Published var manualIP = ""
    @Published var manualPort = ""
    @Published var statusLine = "Ready"

    let discovery = DeviceDiscovery()

    private var twoFactorContinuation: CheckedContinuation<CoreBridge.TwoFactorAction, Never>?
    private var pinContinuation: CheckedContinuation<String?, Never>?
    private var certContinuation: CheckedContinuation<String?, Never>?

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

    func refreshSession() {
        do {
            try CoreBridge.shared.initialize()
            session = try CoreBridge.shared.sessionStatus()
            if let email = session.email {
                self.email = email
                KeychainStore.set(email, account: "email")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshPairings() {
        do {
            pairings = try CoreBridge.shared.listPairings()
            if selectedPairing == nil {
                selectedPairing = pairings.first
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func login() async {
        busy = true
        errorMessage = nil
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
            errorMessage = error.localizedDescription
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
            errorMessage = error.localizedDescription
        }
    }

    func submitTwoFactor() {
        let code = twoFactorCode.filter(\.isNumber)
        twoFactorContinuation?.resume(returning: .code(code))
        twoFactorContinuation = nil
        twoFactorRequest = nil
        twoFactorCode = ""
    }

    func sendSMS(phoneId: UInt32) {
        twoFactorContinuation?.resume(returning: .sms(phoneId))
        twoFactorContinuation = nil
        twoFactorRequest = nil
        twoFactorCode = ""
    }

    func cancelTwoFactor() {
        twoFactorContinuation?.resume(returning: .cancel)
        twoFactorContinuation = nil
        twoFactorRequest = nil
    }

    func submitPin() {
        pinContinuation?.resume(returning: pinCode)
        pinContinuation = nil
        pinPrompt = false
        pinCode = ""
    }

    func cancelPin() {
        pinContinuation?.resume(returning: nil)
        pinContinuation = nil
        pinPrompt = false
    }

    func revokeCert(_ serial: String) {
        certContinuation?.resume(returning: serial)
        certContinuation = nil
        certChoices = []
    }

    func cancelCert() {
        certContinuation?.resume(returning: nil)
        certContinuation = nil
        certChoices = []
    }

    func pair(ip: String, port: UInt16, manual: Bool) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let record = try await CoreBridge.shared.pair(ip: ip, port: port, manual: manual)
            refreshPairings()
            selectedPairing = record
            statusLine = "Paired with \(record.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func pairManual() async {
        guard let port = UInt16(manualPort), !manualIP.isEmpty else {
            errorMessage = "Enter the Apple TV IP address and Remote Pairing port."
            return
        }
        await pair(ip: manualIP, port: port, manual: true)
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
            errorMessage = error.localizedDescription
        }
    }

    func probeSelected() async {
        guard let pairing = selectedPairing else { return }
        busy = true
        defer { busy = false }
        do {
            identity = try await CoreBridge.shared.probe(ip: pairing.ip, port: pairing.port, udid: pairing.udid)
            statusLine = "Connected to \(identity?.name ?? pairing.name)"
        } catch {
            errorMessage = error.localizedDescription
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
            errorMessage = error.localizedDescription
        }
    }

    func install() async {
        guard session.signedIn else {
            errorMessage = "Sign in with your Apple ID first."
            return
        }
        guard let pairing = selectedPairing else {
            errorMessage = "Pair with an Apple TV first."
            return
        }
        guard let ipaURL else {
            errorMessage = "Choose a tvOS .ipa file first."
            return
        }
        busy = true
        errorMessage = nil
        logs.removeAll()
        progress = 0
        defer { busy = false }
        do {
            try await CoreBridge.shared.signAndInstall(
                ipaPath: ipaURL.path,
                ip: pairing.ip,
                port: pairing.port,
                udid: pairing.udid
            )
            statusLine = "Installed on \(pairing.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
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
