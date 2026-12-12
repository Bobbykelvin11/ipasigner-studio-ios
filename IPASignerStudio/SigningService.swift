import Foundation
import UIKit
import ZIPFoundation

enum SigningService {
    struct Job {
        var item: LibraryItem
        var options: ModOptions
        var icon: UIImage?
        var certificate: CertificateRecord?
        var profile: ProfileRecord?
        var password: String
    }

    struct Outcome {
        var record: ExportRecord
        var log: String
    }

    static func run(_ job: Job, progress: @escaping (String) -> Void) async throws -> Outcome {
        try await Task.detached(priority: .userInitiated) { try perform(job, progress: progress) }.value
    }

    /// Copy -> modify -> embed profile -> zsign (when a certificate + profile are chosen) -> repackage.
    static func perform(_ job: Job, progress: (String) -> Void) throws -> Outcome {
        let fm = FileManager.default
        let work = Storage.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        progress("Copying app…")
        try fm.copyItem(at: job.item.folder.appendingPathComponent("Payload"), to: work.appendingPathComponent("Payload"))
        guard let app = IPAInspector.findApp(in: work) else { throw AppError("The library copy of this app is damaged. Import the IPA again.") }

        let original = try Plist.read(app.appendingPathComponent("Info.plist"))
        if let exe = original["CFBundleExecutable"] as? String, MachO.isEncrypted(app.appendingPathComponent(exe)) {
            throw AppError("This app is App Store encrypted (FairPlay) and can't be re-signed. Use a decrypted build you're allowed to use, such as your own or an open-source app.")
        }

        progress("Applying changes…")
        let icons = job.icon.map { BundleModifier.iconPNGs(from: $0) } ?? [:]
        let finalID = try BundleModifier.apply(job.options, to: app, iconPNGs: icons)

        if let profile = job.profile {
            let embedded = app.appendingPathComponent("embedded.mobileprovision")
            try? fm.removeItem(at: embedded)
            try fm.copyItem(at: profile.fileURL, to: embedded)
        }

        var log = ""
        var signed = false
        if let cert = job.certificate, let profileRec = job.profile {
            let profile = try ProvisioningProfile.load(profileRec.fileURL)
            if profile.isExpired { throw AppError("The provisioning profile \"\(profile.name)\" has expired.") }
            let entURL = work.appendingPathComponent("entitlements.plist")
            try Plist.write(profile.resolvedEntitlements(bundleID: finalID), to: entURL, binary: false)
            let info = try Plist.read(app.appendingPathComponent("Info.plist"))
            let exe = app.appendingPathComponent(info["CFBundleExecutable"] as? String ?? "")
            guard fm.fileExists(atPath: exe.path) else { throw AppError("The app's main executable is missing.") }

            progress("Signing with zsign…")
            var req = Native.SignRequest(payloadParent: work, mainExecutable: exe, keyPath: cert.p12URL, certPath: nil,
                                         password: job.password, provisionPath: profileRec.fileURL, entitlementsPath: entURL)
            var (ok, out) = Native.sign(req)
            log = out
            if !ok {
                // Retry with the key + certificate extracted by OpenSSL (handles legacy/AES p12 variants).
                let keys = work.appendingPathComponent("keys", isDirectory: true)
                try? fm.createDirectory(at: keys, withIntermediateDirectories: true)
                if case .success(let pair) = Native.extractP12(cert.p12URL, password: job.password, into: keys) {
                    req.keyPath = pair.0
                    req.certPath = pair.1
                    req.password = ""
                    (ok, out) = Native.sign(req)
                    log += "\n--- retry with extracted key ---\n" + out
                }
                try? fm.removeItem(at: keys)
            }
            guard ok else {
                throw AppError("Signing failed. Check the certificate password and that the profile belongs to this certificate.\n\n" + String(log.suffix(1500)))
            }
            signed = true
        }

        progress("Packing IPA…")
        let finalInfo = try Plist.read(app.appendingPathComponent("Info.plist"))
        let name = finalInfo["CFBundleDisplayName"] as? String ?? finalInfo["CFBundleName"] as? String ?? job.item.displayName
        let version = finalInfo["CFBundleShortVersionString"] as? String ?? ""
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
        let stamp = Int(Date().timeIntervalSince1970)
        let fileName = "\(safe)_\(version.isEmpty ? "1.0" : version)_\(signed ? "signed" : "modified")_\(stamp).ipa"
        let out = Storage.exports.appendingPathComponent(fileName)
        try? fm.removeItem(at: out)
        try fm.zipItem(at: work.appendingPathComponent("Payload", isDirectory: true), to: out,
                       shouldKeepParent: true, compressionMethod: .deflate)

        let record = ExportRecord(id: UUID(), fileName: fileName, displayName: name, bundleID: finalID, version: version,
                                  signed: signed, certificateName: job.certificate?.commonName ?? "",
                                  createdAt: Date(), sizeBytes: Storage.fileSize(out))
        return Outcome(record: record, log: log)
    }
}
