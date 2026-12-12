import Foundation
import SwiftUI

/// AltStore / SideStore / Feather / ESign compatible repos added by the user. Starts empty.
@MainActor
final class StoresStore: ObservableObject {
    @Published private(set) var urls: [String] = []
    @Published private(set) var sources: [String: AppSource] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var loading: Set<String> = []

    private let urlsKey = "stores.urls"

    init() {
        urls = UserDefaults.standard.stringArray(forKey: urlsKey) ?? []
        sources = Storage.load([String: AppSource].self, from: "stores-cache.json") ?? [:]
    }

    private func persist() {
        UserDefaults.standard.set(urls, forKey: urlsKey)
        Storage.save(sources, to: "stores-cache.json")
    }

    struct Hit: Identifiable, Hashable {
        var storeName: String
        var app: SourceApp
        var id: String { storeName + "|" + app.id }
    }

    var totalApps: Int { urls.reduce(0) { $0 + (sources[$1]?.apps.count ?? 0) } }

    func apps(matching query: String, in store: String? = nil) -> [Hit] {
        var out: [Hit] = []
        for u in urls where store == nil || store == u {
            guard let s = sources[u] else { continue }
            for a in s.apps where a.matches(query) { out.append(Hit(storeName: s.name, app: a)) }
        }
        return out
    }

    /// Adds one or more repo URLs (one per line, or separated by spaces/commas). Returns per-URL errors.
    func add(text: String) async -> [String] {
        let parts = text.components(separatedBy: CharacterSet(charactersIn: " ,\n\t\r")).filter { !$0.isEmpty }
        var problems: [String] = []
        if parts.isEmpty { return ["Paste at least one https:// store URL."] }
        for p in parts {
            guard let url = SourceURLNormalizer.normalize(p) else { problems.append("\(p): not a valid link"); continue }
            let key = url.absoluteString
            if urls.contains(key) { problems.append("\(key): already added"); continue }
            loading.insert(key)
            do {
                let src = try await Self.fetch(url)
                urls.append(key)
                sources[key] = src
                errors[key] = nil
                persist()
            } catch {
                problems.append("\(key): \(error.localizedDescription)")
            }
            loading.remove(key)
        }
        return problems
    }

    func remove(at offsets: IndexSet) {
        for i in offsets {
            let k = urls[i]
            sources[k] = nil
            errors[k] = nil
        }
        urls.remove(atOffsets: offsets)
        persist()
    }

    func refreshAll() async {
        for key in urls where !loading.contains(key) {
            guard let url = URL(string: key) else { continue }
            loading.insert(key)
            do {
                sources[key] = try await Self.fetch(url)
                errors[key] = nil
            } catch {
                errors[key] = error.localizedDescription
            }
            loading.remove(key)
        }
        persist()
    }

    nonisolated static func fetch(_ url: URL) async throws -> AppSource {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        req.setValue("IPASignerStudio/1.1 (iOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet: throw AppError("No internet connection.")
            case .timedOut: throw AppError("The store took too long to answer.")
            case .cannotFindHost, .dnsLookupFailed: throw AppError("Can't find that server. Check the link.")
            default: throw AppError(e.localizedDescription)
            }
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppError("The store answered HTTP \(http.statusCode).")
        }
        do { return try AppSource.parse(data, sourceURL: url) }
        catch { throw AppError("This link isn't an AltStore / Feather / ESign style JSON repo.") }
    }
}

/// Downloads IPAs with live progress (URLSessionDownloadDelegate).
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    /// key -> fraction 0...1 (or -1 when the size is unknown)
    @Published var progress: [String: Double] = [:]

    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    private var jobs: [Int: (key: String, done: (Result<URL, Error>) -> Void)] = [:]
    private var finished: [Int: URL] = [:]
    private let lock = NSLock()

    func isDownloading(_ key: String) -> Bool { progress[key] != nil }

    func download(_ url: URL, key: String, completion: @escaping (Result<URL, Error>) -> Void) {
        var req = URLRequest(url: url)
        req.setValue("IPASignerStudio/1.1 (iOS)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        lock.lock(); jobs[task.taskIdentifier] = (key, completion); lock.unlock()
        DispatchQueue.main.async { self.progress[key] = 0 }
        task.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock(); let key = jobs[downloadTask.taskIdentifier]?.key; lock.unlock()
        guard let key else { return }
        let frac = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : -1
        DispatchQueue.main.async { self.progress[key] = frac }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { return }
        let dest = Storage.work.appendingPathComponent(UUID().uuidString + ".ipa")
        if (try? FileManager.default.moveItem(at: location, to: dest)) != nil {
            lock.lock(); finished[downloadTask.taskIdentifier] = dest; lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        let file = finished.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job else { return }
        DispatchQueue.main.async {
            self.progress[job.key] = nil
            if let file { job.done(.success(file)) }
            else if let error { job.done(.failure(AppError("Download failed: \(error.localizedDescription)"))) }
            else {
                let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
                job.done(.failure(AppError("Download failed (HTTP \(status)).")))
            }
        }
    }
}
