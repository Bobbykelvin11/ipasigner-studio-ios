import SwiftUI
import UIKit

@main
struct IPASignerStudioApp: App {
    @StateObject private var certs = CertificateStore()
    @StateObject private var library = LibraryStore()
    @StateObject private var exports = ExportStore()
    @StateObject private var stores = StoresStore()
    @State private var tab = 0
    @State private var openError: String?

    var body: some Scene {
        WindowGroup {
            ContentView(tab: $tab)
                .environmentObject(certs)
                .environmentObject(library)
                .environmentObject(exports)
                .environmentObject(stores)
                .onOpenURL(perform: handleOpen)
                .alert("Couldn't open file", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(openError ?? "") }
        }
    }

    /// "Open In / Share to IPASigner Studio" for .ipa, .p12/.pfx, .mobileprovision and .zip.
    private func handleOpen(_ url: URL) {
        guard url.isFileURL else { return }
        switch url.pathExtension.lowercased() {
        case "ipa":
            tab = 1
            library.importIPA(url)
        case "mobileprovision":
            tab = 0
            do { try certs.importProfile(from: url) } catch { openError = error.localizedDescription }
        case "p12", "pfx":
            tab = 0
            certs.openedFile = .init(url: url)
        case "zip":
            if Self.zipLooksLikeIPA(url) { tab = 1; library.importIPA(url) }
            else { tab = 0; certs.openedFile = .init(url: url) }
        default:
            openError = "IPASigner Studio opens .ipa, .p12, .pfx, .mobileprovision and .zip files."
        }
    }

    /// An IPA is a zip whose entries start with "Payload/" (names are listed in the central directory at the end).
    private static func zipLooksLikeIPA(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let marker = Data("Payload/".utf8)
        if let head = try? h.read(upToCount: 64 * 1024), head.range(of: marker) != nil { return true }
        let size = Storage.fileSize(url)
        let tailStart = UInt64(max(0, size - 2 * 1024 * 1024))
        guard (try? h.seek(toOffset: tailStart)) != nil, let tail = try? h.readToEnd() else { return false }
        return tail.range(of: marker) != nil
    }
}

struct ContentView: View {
    @Binding var tab: Int
    var body: some View {
        TabView(selection: $tab) {
            CertificatesView()
                .tabItem { Label("Certificates", systemImage: "checkmark.seal") }.tag(0)
            LibraryView()
                .tabItem { Label("Library", systemImage: "square.stack.3d.up") }.tag(1)
            StoresView()
                .tabItem { Label("Stores", systemImage: "bag") }.tag(2)
            ExportsView()
                .tabItem { Label("Signed", systemImage: "square.and.arrow.up.on.square") }.tag(3)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(4)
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
