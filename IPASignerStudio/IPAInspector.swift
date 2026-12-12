import Foundation
import UIKit
import ZIPFoundation

enum IPAInspector {
    static func findApp(in root: URL) -> URL? {
        let payload = root.appendingPathComponent("Payload", isDirectory: true)
        let items = (try? FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension.lowercased() == "app" }
    }

    static func names(in folder: URL, ext: String) -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return items.filter { ($0 as NSString).pathExtension.lowercased() == ext }.sorted()
    }

    /// Copies the picked IPA, extracts it with ZIPFoundation and reads its metadata.
    static func importIPA(from url: URL, sourceName: String? = nil) throws -> LibraryItem {
        let fm = FileManager.default
        let id = UUID()
        let tmp = Storage.work.appendingPathComponent("\(id.uuidString).ipa")
        try Storage.importCopy(url, to: tmp)
        defer { try? fm.removeItem(at: tmp) }
        let size = Storage.fileSize(tmp)

        let folder = Storage.library.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try fm.unzipItem(at: tmp, to: folder)
        } catch {
            try? fm.removeItem(at: folder)
            throw AppError("Couldn't extract this file. Is it a valid .ipa? (\(error.localizedDescription))")
        }
        guard let app = findApp(in: folder) else {
            try? fm.removeItem(at: folder)
            throw AppError("No Payload/*.app found. This file isn't a valid IPA.")
        }
        let info: [String: Any]
        do { info = try Plist.read(app.appendingPathComponent("Info.plist")) } catch {
            try? fm.removeItem(at: folder)
            throw AppError("The app's Info.plist is missing or unreadable.")
        }
        let exe = info["CFBundleExecutable"] as? String ?? ""
        let watchDir = app.appendingPathComponent("Watch", isDirectory: true)
        let item = LibraryItem(
            id: id,
            sourceFileName: sourceName ?? url.lastPathComponent,
            displayName: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? app.deletingPathExtension().lastPathComponent,
            bundleID: info["CFBundleIdentifier"] as? String ?? "",
            version: info["CFBundleShortVersionString"] as? String ?? "",
            build: info["CFBundleVersion"] as? String ?? "",
            minimumOS: info["MinimumOSVersion"] as? String ?? "",
            executable: exe,
            sizeBytes: size,
            plugIns: names(in: app.appendingPathComponent("PlugIns"), ext: "appex") + names(in: app.appendingPathComponent("Extensions"), ext: "appex"),
            watchApps: names(in: watchDir, ext: "app"),
            frameworks: names(in: app.appendingPathComponent("Frameworks"), ext: "framework") + names(in: app.appendingPathComponent("Frameworks"), ext: "dylib"),
            encrypted: exe.isEmpty ? false : MachO.isEncrypted(app.appendingPathComponent(exe)),
            importedAt: Date())
        if let iconURL = bestIcon(app: app, info: info), let img = UIImage(contentsOfFile: iconURL.path), let png = img.pngData() {
            try? png.write(to: item.iconURL)
        }
        return item
    }

    static func bestIcon(app: URL, info: [String: Any]) -> URL? {
        var names: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = info[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                names += primary["CFBundleIconFiles"] as? [String] ?? []
                if let n = primary["CFBundleIconName"] as? String { names.append(n) }
            }
        }
        names += info["CFBundleIconFiles"] as? [String] ?? []
        if let n = info["CFBundleIconFile"] as? String { names.append(n) }
        names.append("AppIcon")
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: app.path)) ?? []
        var best: (URL, Int64)?
        for n in names {
            let base = (n as NSString).deletingPathExtension
            for c in contents where c.hasPrefix(base) && c.lowercased().hasSuffix(".png") {
                let u = app.appendingPathComponent(c)
                let s = Storage.fileSize(u)
                if best == nil || s > best!.1 { best = (u, s) }
            }
        }
        return best?.0
    }
}
