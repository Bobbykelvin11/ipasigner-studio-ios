import Foundation

struct ProvisioningProfile {
    var name: String
    var uuid: String
    var appIDName: String
    var appID: String
    var teamID: String
    var teamName: String
    var creation: Date?
    var expiration: Date?
    var devices: [String]
    var provisionsAllDevices: Bool
    var entitlements: [String: Any]
    var developerCertificates: [Data]

    var isExpired: Bool { (expiration ?? .distantFuture) < Date() }

    /// The bundle ID pattern without the team prefix, e.g. "*" or "com.example.app".
    var bundlePattern: String {
        if appID.hasPrefix(teamID + ".") { return String(appID.dropFirst(teamID.count + 1)) }
        return appID
    }

    var kind: String {
        if provisionsAllDevices { return "Enterprise" }
        if devices.isEmpty { return "App Store" }
        if (entitlements["get-task-allow"] as? Bool) == true { return "Development" }
        return "Ad Hoc"
    }

    func matches(bundleID: String) -> Bool {
        let p = bundlePattern
        if p == "*" { return true }
        if p.hasSuffix("*") { return bundleID.hasPrefix(String(p.dropLast())) }
        return p == bundleID
    }

    func contains(certificateSHA1 sha1: String) -> Bool {
        developerCertificates.contains { Hash.sha1Hex($0) == sha1.uppercased() }
    }

    static func load(_ url: URL) throws -> ProvisioningProfile {
        try parse(Data(contentsOf: url))
    }

    static func parse(_ data: Data) throws -> ProvisioningProfile {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: [], in: start.lowerBound..<data.endIndex) else {
            throw AppError("This isn't a valid .mobileprovision file (no embedded plist found).")
        }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let d = try PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [String: Any] else {
            throw AppError("The provisioning profile's plist couldn't be read.")
        }
        let ent = d["Entitlements"] as? [String: Any] ?? [:]
        let team = (d["TeamIdentifier"] as? [String])?.first ?? (ent["com.apple.developer.team-identifier"] as? String ?? "")
        return ProvisioningProfile(
            name: d["Name"] as? String ?? "Unnamed Profile",
            uuid: d["UUID"] as? String ?? "",
            appIDName: d["AppIDName"] as? String ?? "",
            appID: ent["application-identifier"] as? String ?? "",
            teamID: team,
            teamName: d["TeamName"] as? String ?? "",
            creation: d["CreationDate"] as? Date,
            expiration: d["ExpirationDate"] as? Date,
            devices: d["ProvisionedDevices"] as? [String] ?? [],
            provisionsAllDevices: (d["ProvisionsAllDevices"] as? Bool) ?? false,
            entitlements: ent,
            developerCertificates: d["DeveloperCertificates"] as? [Data] ?? []
        )
    }

    /// Profile entitlements with wildcard app/keychain identifiers resolved to the final bundle ID.
    func resolvedEntitlements(bundleID: String) -> [String: Any] {
        var e = entitlements
        let full = "\(teamID).\(bundleID)"
        if let app = e["application-identifier"] as? String, app.hasSuffix("*") { e["application-identifier"] = full }
        if let groups = e["keychain-access-groups"] as? [String] {
            e["keychain-access-groups"] = groups.map { $0 == "\(teamID).*" ? full : $0 }
        }
        return e
    }
}
