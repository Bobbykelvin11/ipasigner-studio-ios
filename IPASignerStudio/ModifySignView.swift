import SwiftUI
import PhotosUI

struct CustomEntryRow: View {
    @Binding var entry: CustomEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Key (e.g. UIRequiresFullScreen)", text: $entry.key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.callout.monospaced())
            Picker("Type", selection: $entry.isBool) {
                Text("String").tag(false)
                Text("Boolean").tag(true)
            }
            .pickerStyle(.segmented)
            if entry.isBool {
                Toggle("Value", isOn: $entry.boolValue)
            } else {
                TextField("Value", text: $entry.stringValue)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        }
        .padding(.vertical, 4)
    }
}

struct ModifySignView: View {
    let item: LibraryItem

    @EnvironmentObject private var certs: CertificateStore
    @EnvironmentObject private var exports: ExportStore
    @Environment(\.dismiss) private var dismiss

    @State private var options = ModOptions()
    @State private var existingKeys: [String] = []
    @State private var loaded = false
    @State private var iconImage: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var showIconFile = false
    @State private var certID: UUID?
    @State private var profileID: UUID?
    @State private var password = ""
    @State private var working = false
    @State private var status = ""
    @State private var errorMessage: String?
    @State private var result: ExportRecord?
    @State private var shareURL: URL?
    @State private var log = ""
    @State private var installRecord: ExportRecord?

    private var selectedCert: CertificateRecord? { certs.certificates.first { $0.id == certID } }
    private var selectedProfile: ProfileRecord? { certs.profiles.first { $0.id == profileID } }
    private var willSign: Bool { selectedCert != nil && selectedProfile != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("App Info") {
                    LabeledField(label: "Display Name", text: $options.displayName)
                    LabeledField(label: "Bundle ID", text: $options.bundleID, mono: true)
                    LabeledField(label: "Version", text: $options.version, mono: true)
                    LabeledField(label: "Build", text: $options.build, mono: true)
                    LabeledField(label: "Minimum iOS", text: $options.minimumOS, mono: true)
                }

                Section("App Icon") {
                    HStack(spacing: 16) {
                        if let iconImage {
                            Image(uiImage: iconImage).resizable().scaledToFill()
                                .frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        } else {
                            AppIconView(url: item.iconURL, size: 60)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $photoItem, matching: .images) { Label("Choose from Photos", systemImage: "photo") }
                            Button { showIconFile = true } label: { Label("Choose from Files", systemImage: "folder") }
                        }
                    }
                    if iconImage != nil {
                        Button("Keep Original Icon", role: .destructive) { iconImage = nil; photoItem = nil }
                    }
                }

                Section {
                    Toggle("Enable Files App Access", isOn: $options.fileSharing)
                    Toggle("Supports Document Browser", isOn: $options.documentBrowser)
                    Toggle("Remove UISupportedDevices", isOn: $options.removeSupportedDevices)
                    Toggle("Strip PlugIns (\(item.plugIns.count) extensions)", isOn: $options.stripPlugIns)
                    Toggle("Strip Watch App (\(item.watchApps.count))", isOn: $options.stripWatch)
                } header: { Text("Options") } footer: {
                    Text("Stripping extensions and the Watch app avoids extra App IDs when signing with a development certificate.")
                }

                Section {
                    ForEach($options.customEntries) { $entry in CustomEntryRow(entry: $entry) }
                        .onDelete { options.customEntries.remove(atOffsets: $0) }
                    Button { options.customEntries.append(CustomEntry()) } label: { Label("Add Key", systemImage: "plus.circle") }
                } header: { Text("Add / Edit Info.plist Keys") } footer: {
                    Text("A key that already exists is overwritten with the value you enter.")
                }

                Section("Remove Info.plist Keys") {
                    DisclosureGroup("Existing keys (\(options.removedKeys.count) marked for removal)") {
                        ForEach(existingKeys, id: \.self) { key in
                            Toggle(isOn: Binding(
                                get: { options.removedKeys.contains(key) },
                                set: { if $0 { options.removedKeys.insert(key) } else { options.removedKeys.remove(key) } })) {
                                Text(key).font(.caption.monospaced())
                            }
                        }
                    }
                }

                Section {
                    Picker("Certificate", selection: $certID) {
                        Text("None (modify only)").tag(UUID?.none)
                        ForEach(certs.certificates) { c in Text(c.commonName).tag(UUID?.some(c.id)) }
                    }
                    Picker("Profile", selection: $profileID) {
                        Text("None").tag(UUID?.none)
                        ForEach(certs.profiles) { p in Text(p.name).tag(UUID?.some(p.id)) }
                    }
                    if selectedCert != nil {
                        SecureField("Certificate Password", text: $password)
                    }
                    ForEach(warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                    }
                } header: { Text("Signing") } footer: {
                    Text(willSign ? "zsign will embed the profile, apply the entitlements and sign every binary on this device."
                                  : "Choose a certificate and profile to sign. Without them, a modified IPA is packaged (with the profile embedded if chosen) ready for signing elsewhere.")
                }

                Section {
                    Button(action: start) {
                        HStack {
                            Spacer()
                            if working { ProgressView().padding(.trailing, 8) }
                            Text(working ? status : (willSign ? "Sign & Export IPA" : "Export Modified IPA")).bold()
                            Spacer()
                        }
                    }
                    .disabled(working)
                }

                if let result {
                    Section("Done") {
                        Label(result.signed ? "Signed IPA ready" : "Modified IPA ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(result.fileName).font(.caption.monospaced())
                        Button { installRecord = result } label: { Label("Install", systemImage: "arrow.down.app") }
                        ShareLink(item: result.url) { Label("Share / Save to Files", systemImage: "square.and.arrow.up") }
                    }
                }
                if !log.isEmpty {
                    Section {
                        DisclosureGroup("Signing Log") {
                            Text(log).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("Modify & Sign")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) }
            }
            .onAppear(perform: loadIfNeeded)
            .onChange(of: photoItem) { newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                        iconImage = img
                    }
                }
            }
            .onChange(of: certID) { id in
                if let id, let saved = Keychain.get(id.uuidString) { password = saved }
                autoPickProfile()
            }
            .fileImporter(isPresented: $showIconFile, allowedContentTypes: [.image]) { res in
                if case .success(let url) = res {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url), let img = UIImage(data: data) { iconImage = img }
                }
            }
            .alert("Couldn't finish", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
            .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
                if let shareURL { ShareSheet(url: shareURL) }
            }
        }
        .sheet(item: $installRecord) { r in InstallSheet(record: r) }
        .interactiveDismissDisabled(working)
    }

    private var warnings: [String] {
        var w: [String] = []
        if let c = selectedCert, c.isExpired { w.append("This certificate has expired.") }
        if let p = selectedProfile {
            if p.isExpired { w.append("This provisioning profile has expired.") }
            if let profile = try? ProvisioningProfile.load(p.fileURL) {
                let id = options.bundleID.trimmingCharacters(in: .whitespaces)
                if !profile.matches(bundleID: id) {
                    w.append("The profile's App ID (\(profile.appID)) doesn't match bundle ID \(id). Change the bundle ID or use a wildcard profile.")
                }
                if let c = selectedCert, !profile.contains(certificateSHA1: c.sha1) {
                    w.append("This profile doesn't include the selected certificate.")
                }
            }
        }
        if selectedCert != nil && selectedProfile == nil { w.append("Pick a provisioning profile to sign.") }
        return w
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let info = item.infoPlist()
        options = ModOptions(info: info, item: item)
        existingKeys = info.keys.sorted()
        if certID == nil { certID = certs.certificates.first(where: { !$0.isExpired })?.id }
    }

    private func autoPickProfile() {
        guard profileID == nil, let c = selectedCert else { return }
        for p in certs.profiles where !p.isExpired {
            if let profile = try? ProvisioningProfile.load(p.fileURL), profile.contains(certificateSHA1: c.sha1) {
                profileID = p.id
                return
            }
        }
    }

    private func start() {
        let job = SigningService.Job(item: item, options: options, icon: iconImage,
                                     certificate: willSign ? selectedCert : nil, profile: selectedProfile, password: password)
        if let c = job.certificate, !password.isEmpty { Keychain.set(password, for: c.id.uuidString) }
        working = true
        status = "Starting…"
        result = nil
        log = ""
        Task {
            do {
                let outcome = try await SigningService.run(job) { msg in
                    DispatchQueue.main.async { status = msg }
                }
                exports.add(outcome.record)
                result = outcome.record
                log = outcome.log
                if outcome.record.signed { installRecord = outcome.record } else { shareURL = outcome.record.url }
            } catch {
                errorMessage = error.localizedDescription
            }
            working = false
        }
    }
}

struct LabeledField: View {
    let label: String
    @Binding var text: String
    var mono = false
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            TextField(label, text: $text)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(mono ? .callout.monospaced() : .callout)
        }
    }
}
