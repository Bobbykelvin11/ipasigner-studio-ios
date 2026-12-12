import Foundation
import Network
import UIKit

/// Tiny loopback HTTP server (Network.framework NWListener) that serves a signed IPA and its
/// itms-services manifest from this iPhone at http://127.0.0.1:<port>/.
final class LocalHTTPServer {
    struct Route { var data: Data?; var file: URL?; var type: String }

    private var listener: NWListener?
    private var routes: [String: Route] = [:]
    private let queue = DispatchQueue(label: "ipasignerstudio.http")
    private let lock = NSLock()
    private(set) var port: UInt16 = 0
    private var sent: [String: Int64] = [:]
    private var hits: [String: Int] = [:]

    func set(_ path: String, _ route: Route) { lock.lock(); routes[path] = route; lock.unlock() }
    func bytesSent(_ path: String) -> Int64 { lock.lock(); defer { lock.unlock() }; return sent[path] ?? 0 }
    func hitCount(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return hits[path] ?? 0 }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        let p: UInt16 = try await withCheckedThrowingContinuation { cont in
            var resumed = false
            l.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    cont.resume(returning: l.port?.rawValue ?? 0)
                case .failed(let e):
                    resumed = true
                    cont.resume(throwing: AppError("Local server failed: \(e.localizedDescription)"))
                default: break
                }
            }
            l.start(queue: queue)
        }
        port = p
        return p
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        receiveHeader(c, buffer: Data())
    }

    private func receiveHeader(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            guard let self else { c.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[buf.startIndex..<r.lowerBound], as: UTF8.self)
                self.respond(c, head: head)
            } else if error != nil || complete || buf.count > 65536 {
                c.cancel()
            } else {
                self.receiveHeader(c, buffer: buf)
            }
        }
    }

    private func respond(_ c: NWConnection, head: String) {
        let first = head.components(separatedBy: "\r\n").first ?? ""
        let parts = first.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        var path = parts.count > 1 ? String(parts[1]) : "/"
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        lock.lock(); let route = routes[path]; hits[path, default: 0] += 1; lock.unlock()
        guard let route else {
            send(c, header: "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", body: nil, file: nil, path: path, headOnly: true)
            return
        }
        let length: Int64 = route.data.map { Int64($0.count) } ?? route.file.map { Storage.fileSize($0) } ?? 0
        let header = "HTTP/1.1 200 OK\r\nContent-Type: \(route.type)\r\nContent-Length: \(length)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        send(c, header: header, body: route.data, file: route.file, path: path, headOnly: method == "HEAD")
    }

    private func send(_ c: NWConnection, header: String, body: Data?, file: URL?, path: String, headOnly: Bool) {
        c.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] _ in
            guard let self, !headOnly else { c.cancel(); return }
            if let body {
                c.send(content: body, completion: .contentProcessed { _ in
                    self.addSent(path, Int64(body.count))
                    c.cancel()
                })
            } else if let file, let h = try? FileHandle(forReadingFrom: file) {
                self.stream(c, h, path)
            } else {
                c.cancel()
            }
        })
    }

    private func stream(_ c: NWConnection, _ h: FileHandle, _ path: String) {
        let chunk = (try? h.read(upToCount: 256 * 1024)) ?? Data()
        if chunk.isEmpty {
            try? h.close()
            c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        c.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { try? h.close(); c.cancel(); return }
            self.addSent(path, Int64(chunk.count))
            self.stream(c, h, path)
        })
    }

    private func addSent(_ path: String, _ n: Int64) { lock.lock(); sent[path, default: 0] += n; lock.unlock() }
}

enum OTAManifest {
    static func xml(ipaURL: String, bundleID: String, version: String, title: String) throws -> Data {
        let plist: [String: Any] = ["items": [[
            "assets": [["kind": "software-package", "url": ipaURL]],
            "metadata": ["bundle-identifier": bundleID, "bundle-version": version.isEmpty ? "1.0" : version,
                         "kind": "software", "title": title] as [String: Any],
        ] as [String: Any]]]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    static var strict: CharacterSet {
        var s = CharacterSet.alphanumerics
        s.insert(charactersIn: "-._~")
        return s
    }

    static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: strict) ?? s }

    static func itms(manifestURL: String) -> URL? {
        URL(string: "itms-services://?action=download-manifest&url=\(enc(manifestURL))")
    }

    /// Fills the user's HTTPS relay template from Settings.
    /// {url} = local manifest URL, {ipa} = local IPA URL, {bundle}, {version}, {title}.
    static func relayURL(template: String, manifest: String, ipa: String, bundle: String, version: String, title: String) -> String? {
        let t = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.lowercased().hasPrefix("https://"), t.contains("{url}") || t.contains("{ipa}") else { return nil }
        return t.replacingOccurrences(of: "{url}", with: enc(manifest))
            .replacingOccurrences(of: "{ipa}", with: enc(ipa))
            .replacingOccurrences(of: "{bundle}", with: enc(bundle))
            .replacingOccurrences(of: "{version}", with: enc(version))
            .replacingOccurrences(of: "{title}", with: enc(title))
    }
}

/// Install flow: local server + itms-services via the user's HTTPS relay, or Share Sheet fallback.
@MainActor
final class InstallManager: ObservableObject {
    static let shared = InstallManager()
    static let relayKey = "otaRelayTemplate"

    enum Phase: Equatable { case idle, starting, waiting, sending, done, failed(String) }

    @Published var phase: Phase = .idle
    @Published var progress: Double = 0
    @Published var localIPAURL = ""
    @Published var localManifestURL = ""

    private var server: LocalHTTPServer?
    private var timer: Timer?
    private var total: Int64 = 0
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    var relayTemplate: String { UserDefaults.standard.string(forKey: Self.relayKey) ?? "" }
    var hasRelay: Bool { OTAManifest.relayURL(template: relayTemplate, manifest: "x", ipa: "x", bundle: "", version: "", title: "") != nil }

    func install(_ r: ExportRecord) async {
        stop()
        guard hasRelay else { phase = .failed("No HTTPS relay set in Settings."); return }
        phase = .starting
        let s = LocalHTTPServer()
        do {
            let port = try await s.start()
            let base = "http://127.0.0.1:\(port)"
            localIPAURL = base + "/app.ipa"
            localManifestURL = base + "/manifest.plist"
            s.set("/app.ipa", .init(data: nil, file: r.url, type: "application/octet-stream"))
            s.set("/manifest.plist", .init(data: try OTAManifest.xml(ipaURL: localIPAURL, bundleID: r.bundleID, version: r.version, title: r.displayName),
                                           file: nil, type: "text/xml"))
            server = s
            total = Storage.fileSize(r.url)
            guard let relay = OTAManifest.relayURL(template: relayTemplate, manifest: localManifestURL, ipa: localIPAURL,
                                                   bundle: r.bundleID, version: r.version, title: r.displayName),
                  let itms = OTAManifest.itms(manifestURL: relay) else {
                fail("The relay template in Settings must start with https:// and contain {url} or {ipa}.")
                return
            }
            beginBackground()
            phase = .waiting
            progress = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            UIApplication.shared.open(itms) { [weak self] ok in
                if !ok { Task { @MainActor in self?.fail("iOS wouldn't open the itms-services install link.") } }
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func tick() {
        guard let s = server else { return }
        let sent = s.bytesSent("/app.ipa")
        if total > 0 { progress = min(1, Double(sent) / Double(total)) }
        if total > 0 && sent >= total {
            phase = .done
            timer?.invalidate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                if self?.phase == .done { self?.stop(keepPhase: true) }
            }
        } else if sent > 0 {
            phase = .sending
        }
    }

    private func fail(_ m: String) {
        stop()
        phase = .failed(m)
    }

    func stop(keepPhase: Bool = false) {
        timer?.invalidate()
        timer = nil
        server?.stop()
        server = nil
        if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask); bgTask = .invalid }
        if !keepPhase { phase = .idle }
    }

    private func beginBackground() {
        if bgTask == .invalid {
            bgTask = UIApplication.shared.beginBackgroundTask(withName: "IPASignerInstall") { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    if self.bgTask != .invalid { UIApplication.shared.endBackgroundTask(self.bgTask); self.bgTask = .invalid }
                }
            }
        }
    }
}
