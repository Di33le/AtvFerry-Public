import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var importerPresented = false

    var body: some View {
        TabView {
            AccountView()
                .tabItem { Label("1. Apple ID", systemImage: "person.crop.circle") }
            DevicesView()
                .tabItem { Label("2. Apple TV", systemImage: "appletv") }
            InstallView(importerPresented: $importerPresented)
                .tabItem { Label("3. Install", systemImage: "square.and.arrow.down") }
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
        .sheet(isPresented: $model.portPickerPresented) {
            PortPickerSheet()
                .environmentObject(model)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil && !model.sheetVisible },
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
                model.reportError(error.localizedDescription)
            }
        }
        .onChange(of: model.sheetVisible) { _, visible in
            if !visible {
                model.flushPendingError()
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
                    Text("Sign in with a free Apple ID. AtvFerry uses that account to sign the Apple TV app.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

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
                    Text("Step 1 · Apple ID")
                }

                Section("Activity") {
                    LiveLogPanel()
                }
            }
            .navigationTitle("Apple ID")
        }
    }
}

struct DevicesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discovery: DeviceDiscovery

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Enter the Apple TV IP, then find the pairing port and confirm the 6-digit PIN on the TV.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField("192.168.0.138", text: $model.appleTVIP)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.title3.monospaced())
                    Button {
                        Task { await model.findPortAndPair() }
                    } label: {
                        Text(model.busy ? "Working…" : "Find Pairing Port & Pair")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || model.appleTVIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Scan Ports") {
                        Task { await model.scanPortsOnly() }
                    }
                    .disabled(model.busy || model.appleTVIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Step 2 · Apple TV IP")
                }

                if !discovery.devices.isEmpty {
                    Section("Detected on Wi-Fi") {
                        ForEach(discovery.devices) { device in
                            Button {
                                model.fillDetectedDevice(device)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(device.name).font(.headline)
                                    Text(device.addressLabel)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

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
                                Text("\(pairing.model) · \(AddressFormat.hostPort(ip: pairing.ip, port: pairing.port))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { model.forget(pairing) }
                        }
                    }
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

                Section("Activity") {
                    LiveLogPanel()
                }
            }
            .navigationTitle("Apple TV")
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
                Text("Step 3 · Pick a tvOS IPA, then sign and install it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                GroupBox("Target") {
                    if let pairing = model.selectedPairing {
                        LabeledContent("Apple TV", value: pairing.name)
                        LabeledContent("Address", value: AddressFormat.hostPort(ip: pairing.ip, port: pairing.port))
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
                }

                Button {
                    Task { await model.install() }
                } label: {
                    Text(model.busy ? "Working…" : "Sign and Install")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)

                LiveLogPanel()
            }
            .padding()
            .navigationTitle("Install")
        }
    }
}

struct LiveLogPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: model.progress)
            Text(model.statusLine)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if model.logs.isEmpty {
                Text("Logs will appear here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(minHeight: 120, maxHeight: 220)
            }
        }
    }
}

struct PortPickerSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List(model.openPorts, id: \.self) { port in
                Button("Use port \(String(port))") {
                    Task { await model.pairSelectedPort(port) }
                }
            }
            .navigationTitle("Open Pairing Ports")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.portPickerPresented = false }
                }
            }
        }
        .presentationDetents([.medium])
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Submit") { model.submitTwoFactor() }
                        .disabled(model.twoFactorCode.filter(\.isNumber).count != 6)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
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
