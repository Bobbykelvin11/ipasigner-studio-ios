import SwiftUI
import UIKit

struct AppIconView: View {
    let url: URL
    var size: CGFloat = 52
    var body: some View {
        Group {
            if let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.2)
                    Image(systemName: "app.dashed").font(.system(size: size * 0.45)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
    }
}

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var showImporter = false

    var body: some View {
        NavigationStack {
            List {
                if library.items.isEmpty {
                    Text("No apps yet. Tap + to import an .ipa from Files.").foregroundStyle(.secondary)
                }
                ForEach(library.items) { item in
                    NavigationLink { IPADetailView(item: item) } label: {
                        HStack(spacing: 12) {
                            AppIconView(url: item.iconURL)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName).font(.headline)
                                Text(item.bundleID).font(.caption).foregroundStyle(.secondary)
                                Text("v\(item.version) (\(item.build)) • \(Storage.sizeString(item.sizeBytes))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { library.delete(at: $0) }
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showImporter = true } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: FileTypes.ipaTypes) { result in
                if case .success(let url) = result { library.importIPA(url) }
            }
            .overlay {
                if let busy = library.busy {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(busy).font(.footnote).multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .alert("Import failed", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(library.errorMessage ?? "") }
        }
    }
}

struct IPADetailView: View {
    let item: LibraryItem
    @EnvironmentObject private var certs: CertificateStore
    @EnvironmentObject private var exports: ExportStore
    @State private var showSign = false
    @State private var info: [String: Any] = [:]

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    AppIconView(url: item.iconURL, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.displayName).font(.title3.bold())
                        Text(item.bundleID).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button { showSign = true } label: {
                    Label("Modify & Sign", systemImage: "signature").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(item.encrypted)
                if item.encrypted {
                    Text("This app is App Store encrypted (FairPlay) and can't be re-signed.").font(.footnote).foregroundStyle(.orange)
                }
            }
            Section("App") {
                InfoRow(label: "Display Name", value: item.displayName)
                InfoRow(label: "Bundle ID", value: item.bundleID)
                InfoRow(label: "Version", value: item.version)
                InfoRow(label: "Build", value: item.build)
                InfoRow(label: "Minimum iOS", value: item.minimumOS)
                InfoRow(label: "Executable", value: item.executable)
                InfoRow(label: "IPA Size", value: Storage.sizeString(item.sizeBytes))
                InfoRow(label: "Encrypted", value: item.encrypted ? "Yes (FairPlay)" : "No")
                InfoRow(label: "Source File", value: item.sourceFileName)
            }
            Section("Extensions (PlugIns)") {
                if item.plugIns.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(item.plugIns, id: \.self) { Label($0, systemImage: "puzzlepiece.extension") }
            }
            Section("Watch Apps") {
                if item.watchApps.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(item.watchApps, id: \.self) { Label($0, systemImage: "applewatch") }
            }
            Section("Frameworks") {
                if item.frameworks.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(item.frameworks, id: \.self) { Text($0).font(.caption.monospaced()) }
            }
            Section {
                NavigationLink { PlistTreeView(title: "Info.plist", node: .init(key: "Info.plist", value: info)) } label: {
                    Label("Info.plist (\(info.count) keys)", systemImage: "list.bullet.rectangle")
                }
            }
        }
        .navigationTitle(item.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { info = item.infoPlist() }
        .sheet(isPresented: $showSign) { ModifySignView(item: item).environmentObject(certs).environmentObject(exports) }
    }
}

struct PlistNode: Identifiable {
    let id = UUID()
    let key: String
    let value: Any

    var children: [PlistNode]? {
        if let d = value as? [String: Any] { return d.keys.sorted().map { PlistNode(key: $0, value: d[$0] as Any) } }
        if let a = value as? [Any] { return a.enumerated().map { PlistNode(key: "Item \($0.offset)", value: $0.element) } }
        return nil
    }
}

struct PlistTreeView: View {
    let title: String
    let node: PlistNode

    var body: some View {
        List(node.children ?? []) { child in
            if let kids = child.children {
                NavigationLink { PlistTreeView(title: child.key, node: child) } label: {
                    HStack {
                        Text(child.key).font(.callout.monospaced())
                        Spacer()
                        Text("\(kids.count) items").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(child.key).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(Plist.describe(child.value)).font(.callout).textSelection(.enabled)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ExportsView: View {
    @EnvironmentObject private var exports: ExportStore
    @State private var installing: ExportRecord?

    var body: some View {
        NavigationStack {
            List {
                if exports.records.isEmpty {
                    Text("Signed and modified IPAs appear here.").foregroundStyle(.secondary)
                }
                ForEach(exports.records) { r in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.displayName).font(.headline)
                            Text(r.bundleID).font(.caption).foregroundStyle(.secondary)
                            Text(r.signed ? "Signed • \(r.certificateName)" : "Modified (unsigned)")
                                .font(.caption2).foregroundStyle(r.signed ? .green : .orange)
                            Text("\(r.createdAt.short) • \(Storage.sizeString(r.sizeBytes))").font(.caption2).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button { installing = r } label: { Label("Install", systemImage: "arrow.down.app") }
                                .buttonStyle(.borderedProminent)
                            ShareLink(item: r.url) { Label("Share / Export", systemImage: "square.and.arrow.up") }
                                .buttonStyle(.bordered)
                        }
                        .font(.footnote)
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { exports.delete(at: $0) }
            }
            .navigationTitle("Signed IPAs")
            .sheet(item: $installing) { r in InstallSheet(record: r) }
        }
    }
}
