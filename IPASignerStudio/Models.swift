import Foundation

struct CertificateRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var fileName: String
    var commonName: String
    var teamID: String
    var organization: String
    var serial: String
    var sha1: String
    var notAfter: Date?
    var importedAt: Date

    var p12URL: URL { Storage.certificates.appendingPathComponent("\(id.uuidString).p12") }
    var isExpired: Bool { (notAfter ?? .distantFuture) < Date() }
}

struct ProfileRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var fileName: String
    var name: String
    var appID: String
    var teamID: String
    var expiration: Date?
    var deviceCount: Int
    var kind: String
    var importedAt: Date

    var fileURL: URL { Storage.profiles.appendingPathComponent("\(id.uuidString).mobileprovision") }
    var isExpired: Bool { (expiration ?? .distantFuture) < Date() }
}

struct LibraryItem: Codable, Identifiable, Hashable {
    var id: UUID
    var sourceFileName: String
    var displayName: String
    var bundleID: String
    var version: String
    var build: String
    var minimumOS: String
    var executable: String
    var sizeBytes: Int64
    var plugIns: [String]
    var watchApps: [String]
    var frameworks: [String]
    var encrypted: Bool
    var importedAt: Date

    var folder: URL { Storage.library.appendingPathComponent(id.uuidString, isDirectory: true) }
    var iconURL: URL { folder.appendingPathComponent("icon.png") }
    var appURL: URL? { IPAInspector.findApp(in: folder) }
    func infoPlist() -> [String: Any] {
        guard let app = appURL else { return [:] }
        return (try? Plist.read(app.appendingPathComponent("Info.plist"))) ?? [:]
    }
}

struct ExportRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var fileName: String
    var displayName: String
    var bundleID: String
    var version: String
    var signed: Bool
    var certificateName: String
    var createdAt: Date
    var sizeBytes: Int64

    var url: URL { Storage.exports.appendingPathComponent(fileName) }
}

struct CustomEntry: Identifiable, Equatable {
    var id = UUID()
    var key: String = ""
    var isBool: Bool = false
    var stringValue: String = ""
    var boolValue: Bool = true
}

/// Everything the user can change before signing.
struct ModOptions {
    var displayName = ""
    var bundleID = ""
    var version = ""
    var build = ""
    var minimumOS = ""
    var fileSharing = false
    var documentBrowser = false
    var removeSupportedDevices = false
    var stripPlugIns = false
    var stripWatch = false
    var customEntries: [CustomEntry] = []
    var removedKeys: Set<String> = []

    init() {}

    init(info: [String: Any], item: LibraryItem) {
        displayName = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? item.displayName
        bundleID = info["CFBundleIdentifier"] as? String ?? item.bundleID
        version = info["CFBundleShortVersionString"] as? String ?? item.version
        build = info["CFBundleVersion"] as? String ?? item.build
        minimumOS = info["MinimumOSVersion"] as? String ?? item.minimumOS
        fileSharing = (info["UIFileSharingEnabled"] as? Bool) ?? false
        documentBrowser = (info["UISupportsDocumentBrowser"] as? Bool) ?? false
    }
}
