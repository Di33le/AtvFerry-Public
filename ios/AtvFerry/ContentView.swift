import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var importerPresented = false

    var body: some View {
        TabView {
            AccountView()
                .tabItem { Label("Apple ID", systemImage: "person.crop.circle") }
            DevicesView()
                .tabItem { Label("Apple TV", systemImage: "appletv") }
            InstallView(importerPresented: $importerPresented)
                .tabItem { Label("Install", systemImage: "square.and.arrow.down") }
        }
        .tint(Color(red: 0.93, green: 0.55, blue: 0.18))
        .sheet(isPresented: Binding(
            get: { model.twoFactorRequest != nil },
            set: { if !$0 { model.cancelTwoFactor() } }
        )) {
            TwoFactorSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.pinPrompt) {
            PinSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: Binding(
            get: { !model.certChoices.isEmpty },
            set: { if !$0 { model.cancelCert() } }
        )) {
            CertSheet()
                .environmentObject(model)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .fileImporter(
            isPresented: $importerPresented,
            allowedContentTypes: [.ipa, .zip, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    model.pickIPA(url)
                }
            case .failure(let error):
                model.errorMessage = error.localizedDescription
            }
        }
    }
}

struct AccountView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.session.signedIn {
                        LabeledContent("Apple ID", value: model.session.email ?? model.email)
                        if let name = model.session.firstName, !name.isEmpty {
                            LabeledContent("Name", value: name)
                        }
                        if let team = model.session.teamId, !team.isEmpty {
                            LabeledContent("Team", value: team)
                        }
                        Button("Sign Out", role: .destructive, action: model.logout)
                    } else {
                        TextField("Apple ID email", text: $model.email)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.emailAddress)
                            .autocorrectionDisabled()
                        SecureField("Password", text: $model.password)
                        TextField("Anisette v3 server", text: $model.anisetteURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button {
                            Task { await model.login() }
                        } label: {
                            if model.busy {
                                ProgressView()
                            } else {
                                Text("Sign In")
                            }
                        }
                        .disabled(model.busy || model.email.isEmpty || model.password.isEmpty)
                    }
                } header: {
                    Text("Free Apple ID")
                } footer: {
                    Text("Uses SRP-6a and a remote Anisette v3 server. Default is \(CoreBridge.shared.defaultAnisetteURL()); fallback is \(CoreBridge.shared.fallbackAnisetteURL()). Trusted-device and SMS 6-digit codes are entered in the app.")
                }

                Section("This build") {
                    Text("Single-target iOS app. No Network Extension, Packet Tunnel, App Groups, or paid developer entitlements.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("AtvFerry")
        }
    }
}

struct DevicesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discovery: DeviceDiscovery

    var body: some View {
        NavigationStack {
            List {
                Section("Paired") {
                    if model.pairings.isEmpty {
                        Text("No Apple TV paired yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.pairings) { pairing in
                        Button {
                            model.selectedPairing = pairing
                            Task { await model.probeSelected() }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pairing.name).font(.headline)
                                Text("\(pairing.model) · \(pairing.ip):\(pairing.port)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { model.forget(pairing) }
                        }
                    }
                }

                Section("Nearby") {
                    if discovery.devices.isEmpty {
                        Text(discovery.isScanning ? "Scanning the local network…" : "No devices found.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(discovery.devices) { device in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(device.name).font(.headline)
                            Text(device.endpointDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let host = device.host, let port = device.port {
                                Text("\(host):\(port)")
                                    .font(.caption.monospaced())
                                Button(device.serviceType.contains("manual") ? "Pair with PIN" : "Use this port") {
                                    Task {
                                        if device.serviceType.contains("manual") || model.pairings.isEmpty {
                                            await model.pair(ip: host, port: port, manual: false)
                                        } else if var selected = model.selectedPairing {
                                            selected.ip = host
                                            selected.port = port
                                            model.selectedPairing = selected
                                        } else {
                                            await model.pair(ip: host, port: port, manual: false)
                                        }
                                    }
                                }
                            } else {
                                Text("Resolving address…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("Manual IP") {
                    TextField("Apple TV IP", text: $model.manualIP)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                    TextField("Remote Pairing port", text: $model.manualPort)
                        .keyboardType(.numberPad)
                    Button("Pair with PIN") {
                        Task { await model.pairManual() }
                    }
                    .disabled(model.busy)
                }

                if let identity = model.identity {
                    Section("Connected") {
                        LabeledContent("Name", value: identity.name)
                        LabeledContent("UDID", value: identity.udid)
                        LabeledContent("Model", value: identity.productType)
                        LabeledContent("tvOS", value: identity.productVersion)
                        LabeledContent("Developer Mode", value: identity.developerMode ? "On" : "Off")
                    }
                }
            }
            .navigationTitle("Apple TV")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(discovery.isScanning ? "Stop" : "Scan") {
                        if discovery.isScanning {
                            discovery.stop()
                        } else {
                            discovery.start()
                        }
                    }
                }
            }
            .onAppear { discovery.start() }
            .onDisappear { discovery.stop() }
        }
    }
}

struct InstallView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var importerPresented: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Target") {
                    if let pairing = model.selectedPairing {
                        LabeledContent("Apple TV", value: pairing.name)
                        LabeledContent("Address", value: "\(pairing.ip):\(pairing.port)")
                    } else {
                        Text("Pair an Apple TV on the Apple TV tab.")
                            .foregroundStyle(.secondary)
                    }
                }

                GroupBox("Package") {
                    HStack {
                        Text(model.ipaName ?? "No IPA selected")
                        Spacer()
                        Button("Choose IPA") { importerPresented = true }
                    }
                    Text("Large tvOS packages such as 75 MB Stremio builds are copied into the app sandbox before signing.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task { await model.install() }
                } label: {
                    Text(model.busy ? "Working…" : "Sign and Install")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)

                ProgressView(value: model.progress)
                Text(model.statusLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding()
            .navigationTitle("Install")
        }
    }
}

struct TwoFactorSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(model.twoFactorRequest?.method == "sms"
                         ? "Enter the 6-digit code sent by SMS."
                         : "Enter the 6-digit code shown on your trusted Apple device.")
                    TextField("123456", text: $model.twoFactorCode)
                        .keyboardType(.numberPad)
                        .font(.title.monospaced())
                }
                if let phones = model.twoFactorRequest?.trustedPhoneNumbers, !phones.isEmpty {
                    Section("SMS fallback") {
                        ForEach(phones) { phone in
                            Button("Text \(phone.numberWithDialCode)") {
                                model.sendSMS(phoneId: phone.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Verification Code")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelTwoFactor() }
                }
                ToolbarItem(placement: confirmationAction) {
                    Button("Submit") { model.submitTwoFactor() }
                        .disabled(model.twoFactorCode.filter(\.isNumber).count != 6)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var confirmationAction: ToolbarItemPlacement { .confirmationAction }
}

struct PinSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Text("Enter the 6-digit PIN shown on the Apple TV.")
                TextField("000000", text: $model.pinCode)
                    .keyboardType(.numberPad)
                    .font(.title.monospaced())
            }
            .navigationTitle("Pair Apple TV")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelPin() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pair") { model.submitPin() }
                        .disabled(model.pinCode.filter(\.isNumber).count != 6)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct CertSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List(model.certChoices) { cert in
                Button {
                    model.revokeCert(cert.serial)
                } label: {
                    VStack(alignment: .leading) {
                        Text(cert.name.isEmpty ? cert.serial : cert.name)
                        Text(cert.machine.isEmpty ? cert.serial : "\(cert.machine) · \(cert.serial)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Revoke a Certificate")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelCert() }
                }
            }
        }
    }
}
