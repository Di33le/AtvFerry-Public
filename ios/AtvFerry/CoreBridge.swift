import Foundation

struct SessionStatus: Codable {
    var signedIn: Bool
    var email: String?
    var firstName: String?
    var teamId: String?

    enum CodingKeys: String, CodingKey {
        case signedIn = "signed_in"
        case email
        case firstName = "first_name"
        case teamId = "team_id"
    }
}

struct PairingRecord: Codable, Identifiable, Hashable {
    var udid: String
    var name: String
    var model: String
    var ip: String
    var port: UInt16
    var tunnelPort: UInt16?
    var manual: Bool
    var accountId: String

    var id: String { udid }

    enum CodingKeys: String, CodingKey {
        case udid, name, model, ip, port, manual
        case tunnelPort = "tunnel_port"
        case accountId = "account_id"
    }
}

struct DeviceIdentity: Codable {
    var name: String
    var udid: String
    var productType: String
    var productVersion: String
    var deviceClass: String
    var developerMode: Bool
    var personalizedImageMounted: Bool

    enum CodingKeys: String, CodingKey {
        case name, udid
        case productType = "product_type"
        case productVersion = "product_version"
        case deviceClass = "device_class"
        case developerMode = "developer_mode"
        case personalizedImageMounted = "personalized_image_mounted"
    }
}

struct TwoFactorRequest: Codable {
    var method: String
    var trustedPhoneNumbers: [TrustedPhone]

    enum CodingKeys: String, CodingKey {
        case method
        case trustedPhoneNumbers = "trusted_phone_numbers"
    }
}

struct TrustedPhone: Codable, Identifiable, Hashable {
    var id: UInt32
    var lastTwoDigits: String
    var numberWithDialCode: String

    enum CodingKeys: String, CodingKey {
        case id
        case lastTwoDigits = "last_two_digits"
        case numberWithDialCode = "number_with_dial_code"
    }
}

struct CertChoice: Codable, Identifiable, Hashable {
    var serial: String
    var name: String
    var machine: String
    var id: String { serial }
}

enum CoreError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

final class CoreBridge: @unchecked Sendable {
    static let shared = CoreBridge()

    private let queue = DispatchQueue(label: "org.atvferry.core", qos: .userInitiated)
    private var initialized = false

    var onLog: ((String, Int, String) -> Void)?
    var onTwoFactor: ((TwoFactorRequest) async -> TwoFactorAction)?
    var onPin: (() async -> String?)?
    var onCertRevoke: (([CertChoice]) async -> String?)?

    enum TwoFactorAction {
        case code(String)
        case sms(UInt32)
        case cancel
    }

    func initialize() throws {
        if initialized { return }
        let dir = try Self.dataDirectory()
        var err = [CChar](repeating: 0, count: 1024)
        let rc = dir.path.withCString { path in
            atv_core_init(path, &err, err.count)
        }
        if rc != 0 {
            throw CoreError.message(Self.cString(err))
        }
        initialized = true
    }

    func defaultAnisetteURL() -> String {
        var buf = [CChar](repeating: 0, count: 256)
        _ = atv_core_default_anisette_url(&buf, buf.count)
        return Self.cString(buf)
    }

    func fallbackAnisetteURL() -> String {
        var buf = [CChar](repeating: 0, count: 256)
        _ = atv_core_fallback_anisette_url(&buf, buf.count)
        return Self.cString(buf)
    }

    func sessionStatus() throws -> SessionStatus {
        try initialize()
        var json = [CChar](repeating: 0, count: 4096)
        var err = [CChar](repeating: 0, count: 1024)
        let rc = atv_core_session_status(&json, json.count, &err, err.count)
        if rc != 0 { throw CoreError.message(Self.cString(err)) }
        return try JSONDecoder().decode(SessionStatus.self, from: Data(Self.cString(json).utf8))
    }

    func login(email: String, password: String, anisetteURL: String) async throws {
        try initialize()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                let ctx = Unmanaged.passUnretained(self).toOpaque()
                var err = [CChar](repeating: 0, count: 2048)
                let rc = email.withCString { emailPtr in
                    password.withCString { passPtr in
                        anisetteURL.withCString { urlPtr in
                            atv_core_login(emailPtr, passPtr, urlPtr, tfaTrampoline, logTrampoline, ctx, &err, err.count)
                        }
                    }
                }
                if rc == 0 {
                    cont.resume()
                } else {
                    cont.resume(throwing: CoreError.message(Self.cString(err)))
                }
            }
        }
    }

    func logout() throws {
        try initialize()
        var err = [CChar](repeating: 0, count: 1024)
        if atv_core_logout(&err, err.count) != 0 {
            throw CoreError.message(Self.cString(err))
        }
    }

    func scanPairingPorts(ip: String) async throws -> [UInt16] {
        try initialize()
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                let ctx = Unmanaged.passUnretained(self).toOpaque()
                var json = [CChar](repeating: 0, count: 8192)
                var err = [CChar](repeating: 0, count: 2048)
                let rc = ip.withCString { ipPtr in
                    atv_core_scan_pairing_ports(ipPtr, logTrampoline, ctx, &json, json.count, &err, err.count)
                }
                if rc == 0 {
                    do {
                        let ports = try JSONDecoder().decode([UInt16].self, from: Data(Self.cString(json).utf8))
                        cont.resume(returning: ports)
                    } catch {
                        cont.resume(throwing: error)
                    }
                } else {
                    cont.resume(throwing: CoreError.message(Self.cString(err)))
                }
            }
        }
    }

    func pair(ip: String, port: UInt16, manual: Bool) async throws -> PairingRecord {
        try initialize()
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                let ctx = Unmanaged.passUnretained(self).toOpaque()
                var json = [CChar](repeating: 0, count: 4096)
                var err = [CChar](repeating: 0, count: 2048)
                let rc = ip.withCString { ipPtr in
                    "AtvFerry".withCString { hostPtr in
                        atv_core_pair(ipPtr, port, hostPtr, manual ? 1 : 0, pinTrampoline, logTrampoline, ctx, &json, json.count, &err, err.count)
                    }
                }
                if rc == 0 {
                    do {
                        let record = try JSONDecoder().decode(PairingRecord.self, from: Data(Self.cString(json).utf8))
                        cont.resume(returning: record)
                    } catch {
                        cont.resume(throwing: error)
                    }
                } else {
                    cont.resume(throwing: CoreError.message(Self.cString(err)))
                }
            }
        }
    }

    func listPairings() throws -> [PairingRecord] {
        try initialize()
        var json = [CChar](repeating: 0, count: 16_384)
        var err = [CChar](repeating: 0, count: 1024)
        if atv_core_list_pairings(&json, json.count, &err, err.count) != 0 {
            throw CoreError.message(Self.cString(err))
        }
        return try JSONDecoder().decode([PairingRecord].self, from: Data(Self.cString(json).utf8))
    }

    func forgetPairing(udid: String) throws {
        try initialize()
        var err = [CChar](repeating: 0, count: 1024)
        let rc = udid.withCString { atv_core_forget_pairing($0, &err, err.count) }
        if rc != 0 { throw CoreError.message(Self.cString(err)) }
    }

    func probe(ip: String, port: UInt16, tunnelPort: UInt16, udid: String) async throws -> DeviceIdentity {
        try initialize()
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                let ctx = Unmanaged.passUnretained(self).toOpaque()
                var json = [CChar](repeating: 0, count: 4096)
                var err = [CChar](repeating: 0, count: 2048)
                let rc = ip.withCString { ipPtr in
                    udid.withCString { udidPtr in
                        atv_core_probe_device(ipPtr, port, tunnelPort, udidPtr, logTrampoline, ctx, &json, json.count, &err, err.count)
                    }
                }
                if rc == 0 {
                    do {
                        cont.resume(returning: try JSONDecoder().decode(DeviceIdentity.self, from: Data(Self.cString(json).utf8)))
                    } catch {
                        cont.resume(throwing: error)
                    }
                } else {
                    cont.resume(throwing: CoreError.message(Self.cString(err)))
                }
            }
        }
    }

    func signAndInstall(ipaPath: String, ip: String, port: UInt16, tunnelPort: UInt16, udid: String) async throws {
        try initialize()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                let ctx = Unmanaged.passUnretained(self).toOpaque()
                var err = [CChar](repeating: 0, count: 4096)
                let rc = ipaPath.withCString { ipaPtr in
                    ip.withCString { ipPtr in
                        udid.withCString { udidPtr in
                            atv_core_sign_and_install(ipaPtr, ipPtr, port, tunnelPort, udidPtr, certTrampoline, logTrampoline, ctx, &err, err.count)
                        }
                    }
                }
                if rc == 0 {
                    cont.resume()
                } else {
                    cont.resume(throwing: CoreError.message(Self.cString(err)))
                }
            }
        }
    }

    fileprivate func handleLog(stage: String, progress: Int, message: String) {
        DispatchQueue.main.async {
            self.onLog?(stage, progress, message)
        }
    }

    fileprivate func handleTwoFactor(requestJSON: String) -> String? {
        guard let data = requestJSON.data(using: .utf8),
              let request = try? JSONDecoder().decode(TwoFactorRequest.self, from: data) else {
            return nil
        }
        let semaphore = DispatchSemaphore(value: 0)
        var action: TwoFactorAction = .cancel
        Task {
            if let handler = self.onTwoFactor {
                action = await handler(request)
            }
            semaphore.signal()
        }
        semaphore.wait()
        switch action {
        case .code(let code):
            return #"{"type":"code","code":"\#(code)"}"#
        case .sms(let id):
            return #"{"type":"sms","phone_id":\#(id)}"#
        case .cancel:
            return nil
        }
    }

    fileprivate func handlePin() -> String? {
        let semaphore = DispatchSemaphore(value: 0)
        var pin: String?
        Task {
            pin = await self.onPin?()
            semaphore.signal()
        }
        semaphore.wait()
        return pin
    }

    fileprivate func handleCert(json: String) -> String? {
        let certs = (try? JSONDecoder().decode([CertChoice].self, from: Data(json.utf8))) ?? []
        let semaphore = DispatchSemaphore(value: 0)
        var serial: String?
        Task {
            serial = await self.onCertRevoke?(certs)
            semaphore.signal()
        }
        semaphore.wait()
        return serial
    }

    private static func dataDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("AtvFerry", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func cString(_ buffer: [CChar]) -> String {
        String(cString: buffer)
    }
}

private func logTrampoline(stage: UnsafePointer<CChar>?, progress: Int32, message: UnsafePointer<CChar>?, ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let bridge = Unmanaged<CoreBridge>.fromOpaque(ctx).takeUnretainedValue()
    bridge.handleLog(
        stage: stage.map { String(cString: $0) } ?? "",
        progress: Int(progress),
        message: message.map { String(cString: $0) } ?? ""
    )
}

private func tfaTrampoline(request: UnsafePointer<CChar>?, out: UnsafeMutablePointer<CChar>?, outLen: Int, ctx: UnsafeMutableRawPointer?) -> Int32 {
    guard let ctx, let request, let out else { return 1 }
    let bridge = Unmanaged<CoreBridge>.fromOpaque(ctx).takeUnretainedValue()
    guard let json = bridge.handleTwoFactor(requestJSON: String(cString: request)) else { return 1 }
    json.withCString { src in
        strncpy(out, src, outLen - 1)
        out[outLen - 1] = 0
    }
    return 0
}

private func pinTrampoline(out: UnsafeMutablePointer<CChar>?, outLen: Int, ctx: UnsafeMutableRawPointer?) -> Int32 {
    guard let ctx, let out else { return 1 }
    let bridge = Unmanaged<CoreBridge>.fromOpaque(ctx).takeUnretainedValue()
    guard let pin = bridge.handlePin() else { return 1 }
    pin.withCString { src in
        strncpy(out, src, outLen - 1)
        out[outLen - 1] = 0
    }
    return 0
}

private func certTrampoline(certs: UnsafePointer<CChar>?, out: UnsafeMutablePointer<CChar>?, outLen: Int, ctx: UnsafeMutableRawPointer?) -> Int32 {
    guard let ctx, let certs, let out else { return 1 }
    let bridge = Unmanaged<CoreBridge>.fromOpaque(ctx).takeUnretainedValue()
    guard let serial = bridge.handleCert(json: String(cString: certs)) else { return 1 }
    serial.withCString { src in
        strncpy(out, src, outLen - 1)
        out[outLen - 1] = 0
    }
    return 0
}
