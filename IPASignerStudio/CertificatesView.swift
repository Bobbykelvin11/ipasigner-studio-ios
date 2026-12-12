import SwiftUI

struct CertificatesView: View {
    enum ImportKind { case p12, profile }

    @EnvironmentObject private var store: CertificateStore
    @State private var kind: ImportKind = .p12
    @State private var showImporter = false
    @State private var stagedP12: URL?
    @State private var stagedName = ""
    @State private var password = ""
    @State private var askPassword = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.certificates.isEmpty {
                        Text("No certificates yet. Tap + to import a .p12.").foregroundStyle(.secondary)
                    }
                    ForEach(store.certificates) { c in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(c.commonName).font(.headline)
                            Text("Team ID: \(c.teamID.isEmpty ? "—" : c.teamID)").font(.subheadline)
                            if let exp = c.notAfter {
                                Text(c.isExpired ? "Expired \(exp.short)" : "Expires \(exp.short)")
                                    .font(.caption).foregroundStyle(c.isExpired ? Color.red : Color.secondary)
                            }
                            Text(c.fileName).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { store.deleteCertificates(at: $0) }
                } header: { Text("Certificates (.p12)") }

                Section {
                    if store.profiles.isEmpty {
                        Text("No provisioning profiles yet. Tap + to import a .mobileprovision.").foregroundStyle(.secondary)
                    }
                    ForEach(store.profiles) { p in
                        NavigationLink { ProfileDetailView(record: p) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.name).font(.headline)
                                Text(p.appID).font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    Text(p.kind)
                                    Text("•")
                                    Text("\(p.deviceCount) devices")
                                    if let exp = p.expiration {
                                        Text("•")
                                        Text(p.isExpired ? "Expired" : "Expires \(exp.short)").foregroundStyle(p.isExpired ? Color.red : Color.secondary)
                                    }
                                }
                                .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { store.deleteProfiles(at: $0) }
                } header: { Text("Provisioning Profiles") }
            }
            .navigationTitle("Certificates")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { kind = .p12; showImporter = true } label: { Label("Import .p12 Certificate", systemImage: "key") }
                        Button { kind = .profile; showImporter = true } label: { Label("Import .mobileprovision", systemImage: "doc.badge.gearshape") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: kind == .p12 ? FileTypes.p12Types : FileTypes.profileTypes) { result in
                switch result {
                case .success(let url):
                    if kind == .p12 {
                        do {
                            stagedP12 = try CertificateStore.stage(url)
                            stagedName = url.lastPathComponent
                            password = ""
                            askPassword = true
                        } catch { errorMessage = error.localizedDescription }
                    } else {
                        do { try store.importProfile(from: url) } catch { errorMessage = error.localizedDescription }
                    }
                case .failure(let e): errorMessage = e.localizedDescription
                }
            }
            .alert("Certificate Password", isPresented: $askPassword) {
                SecureField("Password", text: $password)
                Button("Import") { finishP12() }
                Button("Cancel", role: .cancel) { cleanupStaged() }
            } message: { Text("Enter the password for \(stagedName).") }
            .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func finishP12() {
        guard let staged = stagedP12 else { return }
        do { try store.importP12(staged: staged, originalName: stagedName, password: password) }
        catch { errorMessage = error.localizedDescription }
        cleanupStaged()
    }

    private func cleanupStaged() {
        if let s = stagedP12 { try? FileManager.default.removeItem(at: s) }
        stagedP12 = nil
        password = ""
    }
}

struct ProfileDetailView: View {
    let record: ProfileRecord
    @EnvironmentObject private var store: CertificateStore
    @State private var profile: ProvisioningProfile?
    @State private var error: String?

    var body: some View {
        List {
            if let p = profile {
                Section("Profile") {
                    InfoRow(label: "Name", value: p.name)
                    InfoRow(label: "Type", value: p.kind)
                    InfoRow(label: "App ID", value: p.appID)
                    InfoRow(label: "App ID Name", value: p.appIDName)
                    InfoRow(label: "Team ID", value: p.teamID)
                    InfoRow(label: "Team", value: p.teamName)
                    InfoRow(label: "Created", value: p.creation?.short ?? "")
                    InfoRow(label: "Expires", value: p.expiration?.short ?? "")
                    InfoRow(label: "Provisioned Devices", value: p.provisionsAllDevices ? "All (Enterprise)" : "\(p.devices.count)")
                    InfoRow(label: "UUID", value: p.uuid)
                }
                Section("Certificates in profile") {
                    let matching = store.certificates.filter { p.contains(certificateSHA1: $0.sha1) }
                    InfoRow(label: "Developer certificates", value: "\(p.developerCertificates.count)")
                    if matching.isEmpty {
                        Text("None of your imported .p12 certificates are in this profile.").font(.footnote).foregroundStyle(.orange)
                    } else {
                        ForEach(matching) { c in Label(c.commonName, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    }
                }
                Section("Entitlements") {
                    ForEach(p.entitlements.keys.sorted(), id: \.self) { k in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k).font(.caption.monospaced())
                            Text(describeDeep(p.entitlements[k] as Any)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
                if !p.devices.isEmpty {
                    Section("Devices") {
                        ForEach(p.devices, id: \.self) { Text($0).font(.caption2.monospaced()) }
                    }
                }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(record.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { profile = try ProvisioningProfile.load(record.fileURL) } catch { self.error = error.localizedDescription }
        }
    }

    private func describeDeep(_ v: Any) -> String {
        if let a = v as? [Any] { return a.map { Plist.describe($0) }.joined(separator: ", ") }
        return Plist.describe(v)
    }
}
