import Foundation

/// Swift wrappers over the bundled zsign + OpenSSL C API (Native/SDSign).
enum Native {
    struct CertInfo: Decodable {
        var cn: String
        var ou: String
        var o: String
        var serial: String
        var sha1: String
        var notBefore: Double
        var notAfter: Double
    }

    static var zsignVersion: String { String(cString: sd_zsign_version()) }

    static func certInfo(der: Data) -> CertInfo? {
        var buf = [CChar](repeating: 0, count: 4096)
        let ok = der.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return sd_cert_info(base, der.count, &buf, buf.count)
        }
        guard ok == 1 else { return nil }
        return try? JSONDecoder().decode(CertInfo.self, from: Data(String(cString: buf).utf8))
    }

    /// Loads a .p12 with OpenSSL (legacy algorithms included) and writes key.der + cert.der into folder.
    static func extractP12(_ p12: URL, password: String, into folder: URL) -> Result<(URL, URL), AppError> {
        let key = folder.appendingPathComponent("key.der"), cert = folder.appendingPathComponent("cert.der")
        var err = [CChar](repeating: 0, count: 1024)
        let ok = sd_p12_extract(p12.path, password, key.path, cert.path, &err, err.count)
        return ok == 1 ? .success((key, cert)) : .failure(AppError(String(cString: err)))
    }

    struct SignRequest {
        var payloadParent: URL
        var mainExecutable: URL
        var keyPath: URL
        var certPath: URL?
        var password: String
        var provisionPath: URL
        var entitlementsPath: URL?
    }

    /// Runs zsign over Payload/*.app in payloadParent. Returns (success, log).
    static func sign(_ r: SignRequest) -> (Bool, String) {
        var logBuf = [CChar](repeating: 0, count: 128 * 1024)
        let ok: Int32 = r.payloadParent.path.withCString { parent in
            r.mainExecutable.path.withCString { exe in
                r.keyPath.path.withCString { key in
                    (r.certPath?.path ?? "").withCString { cert in
                        r.password.withCString { pw in
                            r.provisionPath.path.withCString { prov in
                                (r.entitlementsPath?.path ?? "").withCString { ent in
                                    var o = SDSignOptions()
                                    o.payloadParent = parent
                                    o.mainExecutable = exe
                                    o.keyPath = key
                                    o.certPath = cert
                                    o.password = pw
                                    o.provisionPath = prov
                                    o.entitlementsPath = ent
                                    o.dylibPaths = nil
                                    o.dylibCount = 0
                                    o.loadPaths = nil
                                    o.loadPathCount = 0
                                    o.weakInject = 0
                                    o.injectExtensions = 0
                                    o.adhoc = 0
                                    return sd_sign_bundle(&o, &logBuf, logBuf.count)
                                }
                            }
                        }
                    }
                }
            }
        }
        return (ok == 1, String(cString: logBuf))
    }
}
