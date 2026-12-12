import Foundation
import UIKit

enum BundleModifier {
    static let iconFiles: [(name: String, pixels: Int)] = [
        ("IPSAppIcon60x60@2x.png", 120),
        ("IPSAppIcon60x60@3x.png", 180),
        ("IPSAppIcon76x76~ipad.png", 76),
        ("IPSAppIcon76x76@2x~ipad.png", 152),
        ("IPSAppIcon83.5x83.5@2x~ipad.png", 167),
    ]

    /// Renders square, opaque PNGs (aspect-fill) for every icon size written into the bundle.
    static func iconPNGs(from image: UIImage) -> [String: Data] {
        var out: [String: Data] = [:]
        for f in iconFiles {
            let size = CGSize(width: f.pixels, height: f.pixels)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            out[f.name] = UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
                UIColor.black.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                let s = max(size.width / max(image.size.width, 1), size.height / max(image.size.height, 1))
                let w = image.size.width * s, h = image.size.height * s
                image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
            }
        }
        return out
    }

    /// Applies every option to the .app in place. Returns the final bundle identifier.
    @discardableResult
    static func apply(_ o: ModOptions, to app: URL, iconPNGs: [String: Data]) throws -> String {
        let fm = FileManager.default
        let plistURL = app.appendingPathComponent("Info.plist")
        var info = try Plist.read(plistURL)
        let oldID = info["CFBundleIdentifier"] as? String ?? ""

        func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

        let name = trimmed(o.displayName)
        if !name.isEmpty && name != (info["CFBundleDisplayName"] as? String) {
            info["CFBundleDisplayName"] = name
            info["CFBundleName"] = name
            removeLocalizedNames(app)
        }
        let newID = trimmed(o.bundleID)
        if !newID.isEmpty && newID != oldID {
            info["CFBundleIdentifier"] = newID
            retargetNestedBundles(app, oldID: oldID, newID: newID)
        }
        if !trimmed(o.version).isEmpty { info["CFBundleShortVersionString"] = trimmed(o.version) }
        if !trimmed(o.build).isEmpty { info["CFBundleVersion"] = trimmed(o.build) }
        if !trimmed(o.minimumOS).isEmpty { info["MinimumOSVersion"] = trimmed(o.minimumOS) }

        info["UIFileSharingEnabled"] = o.fileSharing
        if o.fileSharing { info["LSSupportsOpeningDocumentsInPlace"] = true }
        info["UISupportsDocumentBrowser"] = o.documentBrowser
        if o.removeSupportedDevices { info.removeValue(forKey: "UISupportedDevices") }

        for key in o.removedKeys { info.removeValue(forKey: key) }
        for e in o.customEntries {
            let k = trimmed(e.key)
            guard !k.isEmpty else { continue }
            info[k] = e.isBool ? (e.boolValue as Any) : (e.stringValue as Any)
        }

        if !iconPNGs.isEmpty {
            for (file, data) in iconPNGs { try data.write(to: app.appendingPathComponent(file)) }
            info["CFBundleIcons"] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["IPSAppIcon60x60"]]]
            info["CFBundleIcons~ipad"] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["IPSAppIcon60x60", "IPSAppIcon76x76", "IPSAppIcon83.5x83.5"]]]
            info.removeValue(forKey: "CFBundleIconFiles")
            info.removeValue(forKey: "CFBundleIconFile")
        }

        try Plist.write(info, to: plistURL)

        if o.stripPlugIns {
            try? fm.removeItem(at: app.appendingPathComponent("PlugIns"))
            try? fm.removeItem(at: app.appendingPathComponent("Extensions"))
        }
        if o.stripWatch {
            try? fm.removeItem(at: app.appendingPathComponent("Watch"))
            try? fm.removeItem(at: app.appendingPathComponent("com.apple.WatchPlaceholder"))
        }
        return newID.isEmpty ? oldID : newID
    }

    /// Localized InfoPlist.strings would override a new display name, so drop those two keys.
    private static func removeLocalizedNames(_ app: URL) {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: app.path)) ?? []
        for dir in items where dir.hasSuffix(".lproj") {
            let url = app.appendingPathComponent(dir).appendingPathComponent("InfoPlist.strings")
            guard let data = try? Data(contentsOf: url),
                  var dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else { continue }
            dict.removeValue(forKey: "CFBundleDisplayName")
            dict.removeValue(forKey: "CFBundleName")
            try? Plist.write(dict, to: url)
        }
    }

    /// Extensions and Watch apps must keep the parent bundle ID as a prefix.
    private static func retargetNestedBundles(_ app: URL, oldID: String, newID: String) {
        guard !oldID.isEmpty, let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in e where url.lastPathComponent == "Info.plist" {
            let parent = url.deletingLastPathComponent()
            guard parent != app, ["appex", "app"].contains(parent.pathExtension.lowercased()) else { continue }
            guard var d = try? Plist.read(url) else { continue }
            var changed = false
            if let id = d["CFBundleIdentifier"] as? String, id.hasPrefix(oldID) {
                d["CFBundleIdentifier"] = newID + String(id.dropFirst(oldID.count))
                changed = true
            }
            if (d["WKCompanionAppBundleIdentifier"] as? String) == oldID {
                d["WKCompanionAppBundleIdentifier"] = newID
                changed = true
            }
            if var ext = d["NSExtension"] as? [String: Any], var attrs = ext["NSExtensionAttributes"] as? [String: Any],
               let wk = attrs["WKAppBundleIdentifier"] as? String, wk.hasPrefix(oldID) {
                attrs["WKAppBundleIdentifier"] = newID + String(wk.dropFirst(oldID.count))
                ext["NSExtensionAttributes"] = attrs
                d["NSExtension"] = ext
                changed = true
            }
            if changed { try? Plist.write(d, to: url) }
        }
    }
}
