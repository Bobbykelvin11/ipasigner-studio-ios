import SwiftUI
import Security

@MainActor
final class CertificateStore: ObservableObject {
    @Published var certificates: [CertificateRecord] = []
    @Published var profiles: [ProfileRecord] = []

    init() {
        certificates = Storage.load([CertificateRecord].self, from: "certificates.json") ?? []
        profiles = Storage.load([ProfileRecord].self, from: "profiles.json") ?? []
    }

    private func persist() {
        Storage.save(certificates, to: "certificates.json")
        Storage.save(profiles, to: "profiles.json")
    }

    /// Copies a picked file into temp storage right away (the security scope ends after the picker).
    nonisolated static func stage(_ url: URL) throws -> URL {
        let tmp = Storage.work.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try Storage.importCopy(url, to: tmp)
        return tmp
    }

    struct OpenedFile: Identifiable { let id = UUID(); let url: URL }
    /// Set when a .p12 / .zip bundle is opened in the app from another app ("Open In").
    @Published var openedFile: OpenedFile?

    /// Validates the .p12 (SecPKCS12Import first, then OpenSSL with legacy algorithms) and stores it.
    /// Empty passwords are allowed.
    @discardableResult
    func importP12(staged: URL, originalName: String, password: String) throws -> CertificateRecord {
        let data = try Data(contentsOf: staged)
        guard !data.isEmpty else { throw AppError("The .p12 file is empty.") }
        var der: Data?
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
        if status == errSecSuccess, let arr = items as? [[String: Any]], let first = arr.first,
           let identityRef = first[kSecImportItemIdentity as String] {
            let identity = identityRef as! SecIdentity
            var cert: SecCertificate?
            if SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert {
                der = SecCertificateCopyData(cert) as Data
            }
        }
        if der == nil {
            // iOS rejects some valid p12 files (blank password, OpenSSL 3 / legacy RC2 encryption), so try OpenSSL.
            let dir = Storage.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            switch Native.extractP12(staged, password: password, into: dir) {
            case .success(let pair): der = try Data(contentsOf: pair.1)
            case .failure(let e):
                if e.message.lowercased().contains("mac verify") || status == errSecAuthFailed {
                    throw AppError(password.isEmpty ? "This .p12 needs a password. Enter it and tap Save again." : "Wrong password for this .p12 certificate.")
                }
                throw AppError("Couldn't open this .p12 (iOS error \(status)). \(e.message)")
            }
        }
        guard let der, let info = Native.certInfo(der: der) else { throw AppError("Couldn't read the certificate inside this .p12.") }
        if let existing = certificates.first(where: { $0.sha1 == info.sha1 }) {
            Keychain.set(password, for: existing.id.uuidString)
            try? FileManager.default.removeItem(at: existing.p12URL)
            try FileManager.default.copyItem(at: staged, to: existing.p12URL)
            return existing
        }
        let rec = CertificateRecord(
            id: UUID(), fileName: originalName,
            commonName: info.cn.isEmpty ? originalName : info.cn,
            teamID: info.ou, organization: info.o, serial: info.serial, sha1: info.sha1,
            notAfter: info.notAfter > 0 ? Date(timeIntervalSince1970: info.notAfter) : nil,
            importedAt: Date())
        try FileManager.default.copyItem(at: staged, to: rec.p12URL)
        Keychain.set(password, for: rec.id.uuidString)
        certificates.insert(rec, at: 0)
        persist()
        return rec
    }

    /// Picked/opened file: copied in with security-scoped access, then imported.
    func importProfile(from url: URL) throws {
        let staged = try Self.stage(url)
        defer { try? FileManager.default.removeItem(at: staged) }
        try importProfile(localFile: staged, originalName: url.lastPathComponent)
    }

    @discardableResult
    func importProfile(localFile: URL, originalName: String) throws -> ProfileRecord {
        let profile = try ProvisioningProfile.parse(Data(contentsOf: localFile))
        if let existing = profiles.first(where: { !profile.uuid.isEmpty && $0.fileName == originalName && $0.name == profile.name }) {
            try? FileManager.default.removeItem(at: existing.fileURL)
            try FileManager.default.copyItem(at: localFile, to: existing.fileURL)
            return existing
        }
        let rec = ProfileRecord(
            id: UUID(), fileName: originalName, name: profile.name, appID: profile.appID,
            teamID: profile.teamID, expiration: profile.expiration,
            deviceCount: profile.devices.count, kind: profile.kind, importedAt: Date())
        try FileManager.default.copyItem(at: localFile, to: rec.fileURL)
        profiles.insert(rec, at: 0)
        persist()
        return rec
    }

    func deleteCertificates(at offsets: IndexSet) {
        for i in offsets {
            let c = certificates[i]
            try? FileManager.default.removeItem(at: c.p12URL)
            Keychain.delete(c.id.uuidString)
        }
        certificates.remove(atOffsets: offsets)
        persist()
    }

    func deleteProfiles(at offsets: IndexSet) {
        for i in offsets { try? FileManager.default.removeItem(at: profiles[i].fileURL) }
        profiles.remove(atOffsets: offsets)
        persist()
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var items: [LibraryItem] = []
    @Published var busy: String?
    @Published var errorMessage: String?

    init() { items = Storage.load([LibraryItem].self, from: "library.json") ?? [] }

    private func persist() { Storage.save(items, to: "library.json") }

    func importIPA(_ url: URL) {
        busy = "Importing \(url.lastPathComponent)…"
        Task {
            do {
                let item = try await Task.detached(priority: .userInitiated) { try IPAInspector.importIPA(from: url) }.value
                items.insert(item, at: 0)
                persist()
            } catch {
                errorMessage = error.localizedDescription
            }
            busy = nil
        }
    }

    /// Imports an IPA downloaded from a store (local temp file), then deletes the temp file.
    func importDownloaded(_ file: URL, name: String, completion: @escaping (Bool) -> Void) {
        busy = "Adding \(name) to Library…"
        Task {
            do {
                let item = try await Task.detached(priority: .userInitiated) { () throws -> LibraryItem in
                    defer { try? FileManager.default.removeItem(at: file) }
                    return try IPAInspector.importIPA(from: file, sourceName: name)
                }.value
                items.insert(item, at: 0)
                persist()
                completion(true)
            } catch {
                errorMessage = error.localizedDescription
                completion(false)
            }
            busy = nil
        }
    }

    func delete(at offsets: IndexSet) {
        for i in offsets { try? FileManager.default.removeItem(at: items[i].folder) }
        items.remove(atOffsets: offsets)
        persist()
    }
}

@MainActor
final class ExportStore: ObservableObject {
    @Published var records: [ExportRecord] = []

    init() {
        records = (Storage.load([ExportRecord].self, from: "exports.json") ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    private func persist() { Storage.save(records, to: "exports.json") }

    func add(_ r: ExportRecord) {
        records.insert(r, at: 0)
        persist()
    }

    func delete(at offsets: IndexSet) {
        for i in offsets { try? FileManager.default.removeItem(at: records[i].url) }
        records.remove(atOffsets: offsets)
        persist()
    }
}
