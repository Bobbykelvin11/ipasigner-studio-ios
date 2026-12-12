import SwiftUI

struct InstallSheet: View {
    let record: ExportRecord
    @ObservedObject private var installer = InstallManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var share = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.displayName).font(.headline)
                        Text("\(record.bundleID) • v\(record.version)").font(.caption).foregroundStyle(.secondary)
                        Text(record.signed ? "Signed with \(record.certificateName)" : "Not signed. Sign it before installing.")
                            .font(.caption2).foregroundStyle(record.signed ? Color.green : Color.orange)
                    }
                }

                Section {
                    Button { share = true } label: { Label("Open In… (SideStore, AltStore, Files)", systemImage: "square.and.arrow.up") }
                } header: { Text("Install with another app") } footer: {
                    Text("Works without any server: hand the signed IPA to SideStore, AltStore, TrollStore or save it to Files.")
                }

                Section {
                    if installer.hasRelay {
                        Button {
                            Task { await installer.install(record) }
                        } label: { Label("Install Directly (itms-services)", systemImage: "arrow.down.app") }
                        .disabled(!record.signed || installer.phase == .starting || installer.phase == .waiting || installer.phase == .sending)
                        statusView
                    } else {
                        Label("Direct install needs an HTTPS manifest relay. Add one in Settings.", systemImage: "lock.shield")
                            .font(.footnote)
                    }
                } header: { Text("Direct install") } footer: {
                    Text("iOS only installs apps via itms-services:// when the manifest comes from a trusted HTTPS server, so direct install uses your relay URL from Settings; the IPA itself is served from this iPhone.")
                }
            }
            .navigationTitle("Install")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $share) { ShareSheet(url: record.url) }
        }
    }

    @ViewBuilder private var statusView: some View {
        switch installer.phase {
        case .idle: EmptyView()
        case .starting: ProgressView("Starting local server…")
        case .waiting: Text("Waiting for iOS… tap Install on the prompt and keep this app open.").font(.footnote)
        case .sending: ProgressView(value: installer.progress) { Text("iOS is downloading the app… \(Int(installer.progress * 100))%").font(.footnote) }
        case .done: Label("Sent to iOS. The icon should appear on your Home Screen shortly.", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.footnote)
        case .failed(let m): Text(m).font(.footnote).foregroundStyle(.red)
        }
    }
}

struct SettingsView: View {
    @AppStorage(InstallManager.relayKey) private var relay = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("https://your-relay.example/plist?url={url}", text: $relay, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.callout.monospaced())
                } header: { Text("OTA install relay (optional)") } footer: {
                    Text("An HTTPS address you control (or trust) that returns the install manifest. Placeholders: {url} = local manifest URL, {ipa} = local IPA URL, {bundle}, {version}, {title}. Leave empty to install through Open In (SideStore / AltStore).")
                }
                Section("IPASigner Studio") {
                    InfoRow(label: "Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    InfoRow(label: "Signing engine", value: "zsign \(Native.zsignVersion) + OpenSSL")
                    InfoRow(label: "Archive engine", value: "ZIPFoundation")
                }
                Section("How it works") {
                    Text("1. Certificates: tap + and pick your .p12 (or a .zip with .p12 + .mobileprovision), enter the password (it can be empty), Save.")
                    Text("2. Library or Stores: import an .ipa from Files or download one from a store you added.")
                    Text("3. Modify & Sign, then Install or Open In from the Signed tab.")
                }
                Section("Scope") {
                    Text("For your own apps, open-source apps and builds you're allowed to install. FairPlay-encrypted App Store apps can't be re-signed. No in-app purchase unlocking, DRM removal or code injection.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}
