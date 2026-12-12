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
    static func stage(_ url: URL) throws -> URL {
        let tmp = Storage.work.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try Storage.importCopy(url, to: tmp)
        return tmp
    }

    /// Validates the .p12 with SecPKCS12Import (OpenSSL fallback for legacy/AES p12s), then stores it.
    func importP12(staged: URL, originalName: String, password: String) throws {
        let data = try Data(contentsOf: staged)
        var der: Data?
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
        if status == errSecAuthFailed { throw AppError("Wrong password for this .p12 certificate.") }
        if status == errSecSuccess, let arr = items as? [[String: Any]], let first = arr.first,
           let identityRef = first[kSecImportItemIdentity as String] {
            let identity = identityRef as! SecIdentity
            var cert: SecCertificate?
            if SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert {
                der = SecCertificateCopyData(cert) as Data
            }
        }
        if der == nil {
            let dir = Storage.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            switch Native.extractP12(staged, password: password, into: dir) {
            case .success(let pair): der = try Data(contentsOf: pair.1)
            case .failure(let e): throw AppError("Couldn't open this .p12: \(e.message)")
            }
        }
        guard let der, let info = Native.certInfo(der: der) else { throw AppError("Couldn't read the certificate inside this .p12.") }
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
    }

    func importProfile(from url: URL) throws {
        let staged = try Self.stage(url)
        defer { try? FileManager.default.removeItem(at: staged) }
        let profile = try ProvisioningProfile.parse(Data(contentsOf: staged))
        let rec = ProfileRecord(
            id: UUID(), fileName: url.lastPathComponent, name: profile.name, appID: profile.appID,
            teamID: profile.teamID, expiration: profile.expiration,
            deviceCount: profile.devices.count, kind: profile.kind, importedAt: Date())
        try FileManager.default.copyItem(at: staged, to: rec.fileURL)
        profiles.insert(rec, at: 0)
        persist()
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
