import SwiftUI
import UIKit

@main
struct IPASignerStudioApp: App {
    @StateObject private var certs = CertificateStore()
    @StateObject private var library = LibraryStore()
    @StateObject private var exports = ExportStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(certs)
                .environmentObject(library)
                .environmentObject(exports)
                .onOpenURL { url in
                    switch url.pathExtension.lowercased() {
                    case "ipa": library.importIPA(url)
                    case "mobileprovision": try? certs.importProfile(from: url)
                    default: break
                    }
                }
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            CertificatesView()
                .tabItem { Label("Certificates", systemImage: "checkmark.seal") }
            LibraryView()
                .tabItem { Label("Library", systemImage: "square.stack.3d.up") }
            ExportsView()
                .tabItem { Label("Signed", systemImage: "square.and.arrow.up.on.square") }
            AboutView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct InfoRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value.isEmpty ? "—" : value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}

extension Date {
    var short: String { formatted(date: .abbreviated, time: .omitted) }
}

struct AboutView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("IPASigner Studio") {
                    InfoRow(label: "Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    InfoRow(label: "Signing engine", value: "zsign \(Native.zsignVersion) + OpenSSL")
                    InfoRow(label: "Archive engine", value: "ZIPFoundation")
                }
                Section("How it works") {
                    Text("1. Import your .p12 certificate (with its password) and a matching .mobileprovision in Certificates.")
                    Text("2. Import an .ipa in Library and inspect it.")
                    Text("3. Tap Modify & Sign, change the options you want, pick your certificate and profile, then Sign & Export.")
                    Text("Signed IPAs are saved in Files › On My iPhone › IPASigner Studio › Signed IPAs and can be shared from the Signed tab.")
                }
                Section("Scope") {
                    Text("For signing your own apps, open-source apps and builds you're allowed to install. App Store encrypted (FairPlay) apps can't be re-signed. No in-app purchase unlocking, DRM removal or code injection is included.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("About")
        }
    }
}
