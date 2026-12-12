import SwiftUI
import ZIPFoundation

/// Files picked for one certificate import (copied into the app right after picking).
struct StagedCertificate {
    var p12: URL?
    var p12Name = ""
    var profile: URL?
    var profileName = ""
    var password = ""
    var passwordFromFile = false
    var notes: [String] = []
}

enum CertificateStaging {
    /// Copies the picked file into the app (security-scoped access is opened inside importCopy),
    /// then sorts it: .p12/.pfx, .mobileprovision, or a .zip bundle that is extracted.
    static func stage(_ url: URL, into s: inout StagedCertificate) throws {
        let local = try CertificateStore.stage(url)
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mobileprovision", "provisionprofile":
            s.profile = local
            s.profileName = url.lastPathComponent
        case "zip":
            try extractBundle(local, into: &s)
        default:
            // .p12 / .pfx, or a file without a clear extension: sniff it.
            if let head = try? Data(contentsOf: local).prefix(4), head.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
                try extractBundle(local, into: &s)
            } else if let d = try? Data(contentsOf: local), d.range(of: Data("<?xml".utf8)) != nil, d.range(of: Data("ProvisionedDevices".utf8)) != nil || d.range(of: Data("TeamIdentifier".utf8)) != nil {
                s.profile = local
                s.profileName = url.lastPathComponent
            } else {
                s.p12 = local
                s.p12Name = url.lastPathComponent
            }
        }
    }

    static func extractBundle(_ zip: URL, into s: inout StagedCertificate) throws {
        let fm = FileManager.default
        let dir = Storage.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do { try fm.unzipItem(at: zip, to: dir) } catch { throw AppError("Couldn't open this .zip: \(error.localizedDescription)") }
        var found = false
        if let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil) {
            for case let u as URL in e {
                if u.path.contains("__MACOSX") || u.lastPathComponent.hasPrefix("._") { continue }
                let name = u.lastPathComponent.lowercased()
                let ext = u.pathExtension.lowercased()
                if (ext == "p12" || ext == "pfx") && s.p12 == nil {
                    s.p12 = u; s.p12Name = u.lastPathComponent; found = true
                } else if ext == "mobileprovision" && s.profile == nil {
                    s.profile = u; s.profileName = u.lastPathComponent; found = true
                } else if ext == "txt" && (name.contains("pass") || name.contains("pwd") || name.contains("key")) {
                    if let txt = try? String(contentsOf: u, encoding: .utf8) {
                        let line = txt.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
                        // Accept "password: xyz" or just "xyz".
                        var pw = line
                        if let r = line.range(of: ":") , line.lowercased().hasPrefix("pass") { pw = line[r.upperBound...].trimmingCharacters(in: .whitespaces) }
                        s.password = pw
                        s.passwordFromFile = true
                    }
                }
            }
        }
        if !found { throw AppError("No .p12 or .mobileprovision was found inside this .zip.") }
        s.notes.append("Extracted from \(zip.lastPathComponent)")
    }
}

struct CertificatesView: View {
    @EnvironmentObject private var store: CertificateStore
    @State private var showAdd = false
    @State private var showProfileImporter = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showAdd = true } label: {
                        Label("Add Certificate (.p12, .mobileprovision or .zip)", systemImage: "plus.circle.fill")
                    }
                }
                Section {
                    if store.certificates.isEmpty {
                        Text("No certificates yet.").foregroundStyle(.secondary)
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
                        Text("No provisioning profiles yet.").foregroundStyle(.secondary)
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
                        Button { showAdd = true } label: { Label("Add Certificate / .zip", systemImage: "key") }
                        Button { showProfileImporter = true } label: { Label("Import .mobileprovision only", systemImage: "doc.badge.gearshape") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showProfileImporter, allowedContentTypes: FileTypes.profileTypes) { result in
                switch result {
                case .success(let url):
                    do { try store.importProfile(from: url) } catch { errorMessage = "Couldn't import the profile: \(error.localizedDescription)" }
                case .failure(let e): errorMessage = e.localizedDescription
                }
            }
            .sheet(isPresented: $showAdd) { AddCertificateSheet(initialFile: nil).environmentObject(store) }
            .sheet(item: $store.openedFile) { file in AddCertificateSheet(initialFile: file.url).environmentObject(store) }
            .alert("Import failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }
}

struct AddCertificateSheet: View {
    let initialFile: URL?
    @EnvironmentObject private var store: CertificateStore
    @Environment(\.dismiss) private var dismiss
    @State private var staged = StagedCertificate()
    @State private var showImporter = false
    @State private var errorMessage: String?
    @State private var saved: [String] = []
    @State private var didLoadInitial = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { showImporter = true } label: { Label("Choose File…", systemImage: "folder") }
                } header: { Text("1. Pick files") } footer: {
                    Text("Pick a .p12 / .pfx, a .mobileprovision, or a .zip that contains both (a password.txt inside is read automatically). Pick again to add the other file.")
                }
                Section("Selected") {
                    InfoRow(label: "Certificate", value: staged.p12Name.isEmpty ? "None" : staged.p12Name)
                    InfoRow(label: "Profile", value: staged.profileName.isEmpty ? "None" : staged.profileName)
                    ForEach(staged.notes, id: \.self) { Text($0).font(.caption2).foregroundStyle(.secondary) }
                }
                if staged.p12 != nil {
                    Section {
                        SecureField("Password (leave empty if none)", text: $staged.password)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } header: { Text("2. Certificate password") } footer: {
                        Text(staged.passwordFromFile ? "Filled in from the password file in the .zip." : "Empty passwords are allowed.")
                    }
                }
                Section {
                    Button(action: save) { Text("Save").bold().frame(maxWidth: .infinity) }
                        .disabled(staged.p12 == nil && staged.profile == nil)
                }
                if !saved.isEmpty {
                    Section("Saved") { ForEach(saved, id: \.self) { Label($0, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
                }
            }
            .navigationTitle("Add Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: FileTypes.p12Types, allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    for u in urls {
                        do { try CertificateStaging.stage(u, into: &staged) }
                        catch { errorMessage = "\(u.lastPathComponent): \(error.localizedDescription)" }
                    }
                case .failure(let e): errorMessage = e.localizedDescription
                }
            }
            .onAppear {
                guard !didLoadInitial, let f = initialFile else { return }
                didLoadInitial = true
                do { try CertificateStaging.stage(f, into: &staged) } catch { errorMessage = error.localizedDescription }
            }
            .alert("Couldn't import", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func save() {
        var done: [String] = []
        if let p12 = staged.p12 {
            do {
                let rec = try store.importP12(staged: p12, originalName: staged.p12Name, password: staged.password)
                done.append("Certificate: \(rec.commonName)")
                staged.p12 = nil
                staged.p12Name = ""
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        if let prof = staged.profile {
            do {
                let rec = try store.importProfile(localFile: prof, originalName: staged.profileName)
                done.append("Profile: \(rec.name)")
                staged.profile = nil
                staged.profileName = ""
            } catch {
                errorMessage = "Certificate saved, but the profile failed: \(error.localizedDescription)"
                saved += done
                return
            }
        }
        saved += done
        if errorMessage == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { dismiss() } }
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
