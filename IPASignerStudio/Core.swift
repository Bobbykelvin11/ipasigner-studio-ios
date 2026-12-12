import Foundation
import Security
import UniformTypeIdentifiers
import CryptoKit

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Storage {
    static var fm: FileManager { FileManager.default }
    static var documents: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static func dir(_ name: String) -> URL {
        let url = documents.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var certificates: URL { dir("Certificates") }
    static var profiles: URL { dir("Profiles") }
    static var library: URL { dir("Library") }
    static var exports: URL { dir("Signed IPAs") }
    static var work: URL {
        let url = fm.temporaryDirectory.appendingPathComponent("work", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: documents.appendingPathComponent(name), options: .atomic)
        }
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: documents.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Copies a (possibly security-scoped) file picked in the Files app to dest.
    static func importCopy(_ src: URL, to dest: URL) throws {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &coordError) { url in
            do { try FileManager.default.copyItem(at: url, to: dest) } catch { copyError = error }
        }
        if let e = coordError { throw e }
        if let e = copyError { throw e }
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func sizeString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum Keychain {
    static let service = "com.bobbymedia.ipasignerstudio.p12"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        SecItemDelete(base(account) as CFDictionary)
        var add = base(account)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) { SecItemDelete(base(account) as CFDictionary) }
}

enum Plist {
    static func read(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let dict = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw AppError("\(url.lastPathComponent) isn't a property list dictionary.")
        }
        return dict
    }

    static func write(_ dict: [String: Any], to url: URL, binary: Bool = true) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: binary ? .binary : .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }

    static func isBool(_ value: Any) -> Bool {
        CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    }

    static func describe(_ value: Any) -> String {
        if isBool(value) { return (value as? Bool) == true ? "YES" : "NO" }
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        case let d as Date: return d.formatted(date: .abbreviated, time: .shortened)
        case let d as Data: return "<\(d.count) bytes>"
        case let a as [Any]: return "Array (\(a.count))"
        case let d as [String: Any]: return "Dictionary (\(d.count))"
        default: return String(describing: value)
        }
    }
}

enum FileTypes {
    static let ipa = UTType(importedAs: "com.apple.itunes.ipa", conformingTo: .zip)
    static let mobileprovision = UTType(importedAs: "com.apple.mobileprovision", conformingTo: .data)
    static let pfx = UTType(filenameExtension: "pfx") ?? .pkcs12
    // .item and .data keep every file selectable in the Files picker, whatever type iOS guesses for it.
    static var ipaTypes: [UTType] { [ipa, .zip, .item, .data] }
    static var p12Types: [UTType] { [.pkcs12, pfx, mobileprovision, .zip, .item, .data] }
    static var profileTypes: [UTType] { [mobileprovision, .item, .data] }
}

enum Hash {
    static func sha1Hex(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02X", $0) }.joined()
    }
}

/// Minimal Mach-O reader: detects App Store (FairPlay) encrypted binaries, which can't be re-signed.
enum MachO {
    private static func u32(_ d: Data, _ o: Int, big: Bool = false) -> UInt32 {
        guard o + 4 <= d.count else { return 0 }
        let b = [UInt8](d[d.startIndex + o ..< d.startIndex + o + 4])
        return big
            ? (UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
            : (UInt32(b[3]) << 24 | UInt32(b[2]) << 16 | UInt32(b[1]) << 8 | UInt32(b[0]))
    }

    static func isEncrypted(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 4096), head.count >= 8 else { return false }
        let magic = u32(head, 0, big: true)
        if magic == 0xCAFEBABE {
            let n = Int(u32(head, 4, big: true))
            for i in 0..<min(n, 16) {
                let offset = UInt64(u32(head, 8 + i * 20 + 8, big: true))
                if sliceEncrypted(h, offset) { return true }
            }
            return false
        }
        return sliceEncrypted(h, 0)
    }

    private static func sliceEncrypted(_ h: FileHandle, _ offset: UInt64) -> Bool {
        guard (try? h.seek(toOffset: offset)) != nil, let hdr = try? h.read(upToCount: 32), hdr.count >= 28 else { return false }
        let magic = u32(hdr, 0)
        let is64 = magic == 0xFEEDFACF
        guard is64 || magic == 0xFEEDFACE else { return false }
        let ncmds = Int(u32(hdr, 16)), sizeofcmds = Int(u32(hdr, 20))
        guard sizeofcmds > 0, sizeofcmds < 16 * 1024 * 1024 else { return false }
        guard (try? h.seek(toOffset: offset + (is64 ? 32 : 28))) != nil,
              let cmds = try? h.read(upToCount: sizeofcmds) else { return false }
        var p = 0
        for _ in 0..<ncmds {
            let cmd = u32(cmds, p), size = Int(u32(cmds, p + 4))
            if cmd == 0x21 || cmd == 0x2C { return u32(cmds, p + 16) != 0 }
            if size <= 0 { break }
            p += size
            if p >= cmds.count { break }
        }
        return false
    }
}
