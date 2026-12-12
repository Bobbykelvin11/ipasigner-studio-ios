import Foundation

/// An AltStore / SideStore / Feather compatible source (repo JSON).
public struct AppSource: Codable, Equatable, Identifiable {
    public var name: String
    public var identifier: String?
    public var subtitle: String?
    public var iconURL: URL?
    public var website: URL?
    public var apps: [SourceApp]
    public var sourceURL: URL?
    /// Apps hidden by SourceSafety (modded or cracked-style apps).
    public var hiddenCount: Int = 0

    public var id: String { sourceURL?.absoluteString ?? identifier ?? name }

    enum CodingKeys: String, CodingKey { case name, identifier, subtitle, iconURL, website, apps, sourceURL, hiddenCount }

    public init(name: String, identifier: String? = nil, subtitle: String? = nil, iconURL: URL? = nil,
                website: URL? = nil, apps: [SourceApp] = [], sourceURL: URL? = nil) {
        self.name = name; self.identifier = identifier; self.subtitle = subtitle
        self.iconURL = iconURL; self.website = website; self.apps = apps; self.sourceURL = sourceURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.apps) || c.contains(.name) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Not an AltStore source"))
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? "Untitled Source"
        identifier = try? c.decode(String.self, forKey: .identifier)
        subtitle = try? c.decode(String.self, forKey: .subtitle)
        iconURL = LenientURL.decode(c, .iconURL)
        website = LenientURL.decode(c, .website)
        sourceURL = LenientURL.decode(c, .sourceURL)
        hiddenCount = (try? c.decode(Int.self, forKey: .hiddenCount)) ?? 0
        // Skip apps that fail to decode instead of failing the whole source.
        var list: [SourceApp] = []
        if var arr = try? c.nestedUnkeyedContainer(forKey: .apps) {
            while !arr.isAtEnd {
                if let app = try? arr.decode(SourceApp.self) { list.append(app) }
                else { _ = try? arr.decode(Discard.self) }
            }
        }
        apps = list
    }

    public static func parse(_ data: Data, sourceURL: URL? = nil) throws -> AppSource {
        var s = try JSONDecoder().decode(AppSource.self, from: data)
        if let u = sourceURL { s.sourceURL = u }
        s.hiddenCount = s.apps.filter(SourceSafety.isBlocked).count
        s.apps = s.apps.filter { !SourceSafety.isBlocked($0) }
        return s
    }

    struct Discard: Decodable { init(from decoder: Decoder) throws {} }
}

public struct SourceApp: Codable, Equatable, Identifiable, Hashable {
    public var name: String
    public var bundleIdentifier: String
    public var developerName: String?
    public var subtitle: String?
    public var localizedDescription: String?
    public var iconURL: URL?
    public var downloadURL: URL?
    public var version: String?
    public var versionDate: String?
    public var size: Int?
    public var versions: [SourceAppVersion]

    public var id: String { bundleIdentifier + "|" + (resolvedVersion ?? "") + "|" + name }

    /// Top-level downloadURL, else the newest entry in versions[].
    public var resolvedDownloadURL: URL? { downloadURL ?? versions.first(where: { $0.downloadURL != nil })?.downloadURL }
    public var resolvedVersion: String? { version ?? versions.first?.version }
    public var resolvedSize: Int? { size ?? versions.first?.size }
    public var resolvedDescription: String? { localizedDescription ?? versions.first?.localizedDescription }

    enum CodingKeys: String, CodingKey {
        case name, bundleIdentifier, developerName, subtitle, localizedDescription, iconURL, downloadURL, version, versionDate, size, versions
        // ESign / Scarlet style keys
        case down, icon, bundleID, descriptionText = "description", appName
    }

    public init(name: String, bundleIdentifier: String, developerName: String? = nil, subtitle: String? = nil,
                localizedDescription: String? = nil, iconURL: URL? = nil, downloadURL: URL? = nil,
                version: String? = nil, versionDate: String? = nil, size: Int? = nil, versions: [SourceAppVersion] = []) {
        self.name = name; self.bundleIdentifier = bundleIdentifier; self.developerName = developerName
        self.subtitle = subtitle; self.localizedDescription = localizedDescription; self.iconURL = iconURL
        self.downloadURL = downloadURL; self.version = version; self.versionDate = versionDate
        self.size = size; self.versions = versions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = (try? c.decode(String.self, forKey: .name)) ?? (try? c.decode(String.self, forKey: .appName))
        let rawBundle = (try? c.decode(String.self, forKey: .bundleIdentifier)) ?? (try? c.decode(String.self, forKey: .bundleID))
        guard let n = rawName ?? rawBundle, !n.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "App has no name"))
        }
        name = n
        bundleIdentifier = rawBundle ?? n
        developerName = try? c.decode(String.self, forKey: .developerName)
        subtitle = try? c.decode(String.self, forKey: .subtitle)
        localizedDescription = (try? c.decode(String.self, forKey: .localizedDescription)) ?? (try? c.decode(String.self, forKey: .descriptionText))
        iconURL = LenientURL.decode(c, .iconURL) ?? LenientURL.decode(c, .icon)
        downloadURL = LenientURL.decode(c, .downloadURL) ?? LenientURL.decode(c, .down)
        version = LenientString.decode(c, .version)
        versionDate = try? c.decode(String.self, forKey: .versionDate)
        size = LenientInt.decode(c, .size)
        var vs: [SourceAppVersion] = []
        if var arr = try? c.nestedUnkeyedContainer(forKey: .versions) {
            while !arr.isAtEnd {
                if let v = try? arr.decode(SourceAppVersion.self) { vs.append(v) }
                else { _ = try? arr.decode(AppSource.Discard.self) }
            }
        }
        versions = Array(vs.prefix(5))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try c.encodeIfPresent(developerName, forKey: .developerName)
        try c.encodeIfPresent(subtitle, forKey: .subtitle)
        try c.encodeIfPresent(localizedDescription, forKey: .localizedDescription)
        try c.encodeIfPresent(iconURL?.absoluteString, forKey: .iconURL)
        try c.encodeIfPresent(downloadURL?.absoluteString, forKey: .downloadURL)
        try c.encodeIfPresent(version, forKey: .version)
        try c.encodeIfPresent(versionDate, forKey: .versionDate)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encode(versions, forKey: .versions)
    }

    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        return [name, bundleIdentifier, developerName ?? "", subtitle ?? ""].contains { $0.lowercased().contains(q) }
    }
}

public struct SourceAppVersion: Codable, Equatable, Hashable {
    public var version: String?
    public var date: String?
    public var localizedDescription: String?
    public var downloadURL: URL?
    public var size: Int?
    public var minOSVersion: String?

    enum CodingKeys: String, CodingKey { case version, date, localizedDescription, downloadURL, size, minOSVersion }

    public init(version: String?, downloadURL: URL?, size: Int? = nil) {
        self.version = version; self.downloadURL = downloadURL; self.size = size
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = LenientString.decode(c, .version)
        date = try? c.decode(String.self, forKey: .date)
        localizedDescription = try? c.decode(String.self, forKey: .localizedDescription)
        downloadURL = LenientURL.decode(c, .downloadURL)
        size = LenientInt.decode(c, .size)
        minOSVersion = try? c.decode(String.self, forKey: .minOSVersion)
    }
}

enum LenientURL {
    static func decode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> URL? {
        guard let s = try? c.decode(String.self, forKey: key) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return URL(string: t) ?? URL(string: t.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "")
    }
}

enum LenientInt {
    static func decode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        if let i = try? c.decode(Int.self, forKey: key) { return i }
        if let d = try? c.decode(Double.self, forKey: key), d.isFinite, abs(d) < 1e15 { return Int(d) }
        if let s = try? c.decode(String.self, forKey: key) {
            let t = s.trimmingCharacters(in: .whitespaces)
            return Int(t) ?? Double(t).flatMap { $0.isFinite && abs($0) < 1e15 ? Int($0) : nil }
        }
        return nil
    }
}

enum LenientString {
    static func decode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String? {
        if let s = try? c.decode(String.self, forKey: key) { return s }
        if let d = try? c.decode(Double.self, forKey: key) { return String(d) }
        return nil
    }
}

/// Normalizes what the user typed into a source URL.
public enum SourceURLNormalizer {
    public static func normalize(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let lower = t.lowercased()
        if lower.hasPrefix("altstore://source?url=") || lower.hasPrefix("sidestore://source?url=") || lower.hasPrefix("feather://source/") {
            if let r = t.range(of: "url=") ?? t.range(of: "source/") {
                let rest = String(t[r.upperBound...])
                t = rest.removingPercentEncoding ?? rest
            }
        }
        if !t.lowercased().hasPrefix("http://") && !t.lowercased().hasPrefix("https://") { t = "https://" + t }
        guard let u = URL(string: t), let host = u.host, host.contains(".") else { return nil }
        return u
    }
}
