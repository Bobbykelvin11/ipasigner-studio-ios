import SwiftUI
import UIKit

struct RemoteIcon: View {
    let url: URL?
    var size: CGFloat = 48
    var body: some View {
        AsyncImage(url: url) { phase in
            if let img = phase.image { img.resizable().scaledToFill() }
            else { ZStack { Color.secondary.opacity(0.15); Image(systemName: "app.dashed").foregroundStyle(.secondary) } }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
    }
}

struct StoresView: View {
    @EnvironmentObject private var stores: StoresStore
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                if stores.urls.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("No stores yet").font(.headline)
                            Text("Add any AltStore, SideStore, Feather or ESign compatible repo URL. Example format:")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text("https://example.com/apps.json").font(.callout.monospaced())
                            Button { showAdd = true } label: { Label("Add Store URL", systemImage: "plus.circle.fill") }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 6)
                    }
                } else {
                    Section {
                        NavigationLink { StoreAppsView(storeURL: nil, title: "All Apps") } label: {
                            Label("Browse all apps (\(stores.totalApps))", systemImage: "square.grid.2x2")
                        }
                    }
                    Section("Stores") {
                        ForEach(stores.urls, id: \.self) { key in
                            let src = stores.sources[key]
                            NavigationLink { StoreAppsView(storeURL: key, title: src?.name ?? "Store") } label: {
                                HStack(spacing: 12) {
                                    RemoteIcon(url: src?.iconURL, size: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(src?.name ?? key).font(.headline).lineLimit(1)
                                        Text(key).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        if stores.loading.contains(key) {
                                            Text("Loading…").font(.caption2).foregroundStyle(.secondary)
                                        } else if let e = stores.errors[key] {
                                            Text(e).font(.caption2).foregroundStyle(.red).lineLimit(2)
                                        } else {
                                            Text("\(src?.apps.count ?? 0) apps").font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        .onDelete { stores.remove(at: $0) }
                    }
                }
            }
            .navigationTitle("Stores")
            .refreshable { await stores.refreshAll() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showAdd = true } label: { Label("Add Store", systemImage: "plus") }
                }
                if !stores.urls.isEmpty {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { Task { await stores.refreshAll() } } label: { Image(systemName: "arrow.clockwise") }
                    }
                }
            }
            .sheet(isPresented: $showAdd) { AddStoreSheet().environmentObject(stores) }
        }
    }
}

struct AddStoreSheet: View {
    @EnvironmentObject private var stores: StoresStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var working = false
    @State private var problems: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 120)
                        .font(.callout.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let s = UIPasteboard.general.string { text += (text.isEmpty ? "" : "\n") + s }
                    } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                } header: { Text("Store URLs") } footer: {
                    Text("One or more AltStore / SideStore / Feather / ESign JSON repo links, one per line. altstore://source?url= links work too.")
                }
                if !problems.isEmpty {
                    Section("Couldn't add") {
                        ForEach(problems, id: \.self) { Text($0).font(.footnote).foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Add Store")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Add") {
                            working = true
                            Task {
                                problems = await stores.add(text: text)
                                working = false
                                if problems.isEmpty { dismiss() }
                            }
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

struct StoreAppsView: View {
    let storeURL: String?
    let title: String
    @EnvironmentObject private var stores: StoresStore
    @State private var query = ""

    var body: some View {
        let hits = stores.apps(matching: query, in: storeURL)
        List {
            if hits.isEmpty { Text(query.isEmpty ? "No apps in this store." : "No matches.").foregroundStyle(.secondary) }
            ForEach(hits) { hit in
                NavigationLink { StoreAppDetailView(hit: hit) } label: { StoreAppRow(hit: hit) }
            }
        }
        .searchable(text: $query, prompt: "Search apps")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct StoreAppRow: View {
    let hit: StoresStore.Hit
    var body: some View {
        HStack(spacing: 12) {
            RemoteIcon(url: hit.app.iconURL, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.app.name).font(.headline).lineLimit(1)
                Text(hit.app.bundleIdentifier).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    if let v = hit.app.resolvedVersion { Text("v\(v)") }
                    if let s = hit.app.resolvedSize, s > 0 { Text(Storage.sizeString(Int64(s))) }
                    Text(hit.storeName).lineLimit(1)
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            GetButton(app: hit.app)
        }
    }
}

struct GetButton: View {
    let app: SourceApp
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var errorMessage: String?
    @State private var done = false

    private var key: String { app.id }

    var body: some View {
        Group {
            if let p = downloads.progress[key] {
                if p >= 0 {
                    ProgressView(value: p).frame(width: 60)
                } else {
                    ProgressView()
                }
            } else if done {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("GET") { start() }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(app.resolvedDownloadURL == nil)
            }
        }
        .alert("Download failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func start() {
        guard let url = app.resolvedDownloadURL else { errorMessage = "This app has no download link."; return }
        DownloadManager.shared.download(url, key: key) { result in
            switch result {
            case .success(let file):
                library.importDownloaded(file, name: "\(app.name).ipa") { ok in done = ok }
            case .failure(let e):
                errorMessage = e.localizedDescription
            }
        }
    }
}

struct StoreAppDetailView: View {
    let hit: StoresStore.Hit
    @ObservedObject private var downloads = DownloadManager.shared

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    RemoteIcon(url: hit.app.iconURL, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.app.name).font(.title3.bold())
                        if let d = hit.app.developerName { Text(d).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    GetButton(app: hit.app)
                }
                if let p = downloads.progress[hit.app.id], p >= 0 {
                    ProgressView(value: p) { Text("Downloading \(Int(p * 100))%").font(.caption) }
                }
            }
            Section("Details") {
                InfoRow(label: "Bundle ID", value: hit.app.bundleIdentifier)
                InfoRow(label: "Version", value: hit.app.resolvedVersion ?? "")
                InfoRow(label: "Size", value: hit.app.resolvedSize.map { Storage.sizeString(Int64($0)) } ?? "")
                InfoRow(label: "Store", value: hit.storeName)
            }
            if let d = hit.app.resolvedDescription, !d.isEmpty {
                Section("Description") { Text(d).font(.callout) }
            }
            Section {
                Text("Downloaded IPAs go straight into your Library, ready to Modify & Sign.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(hit.app.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
