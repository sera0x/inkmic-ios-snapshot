import CryptoKit
import Foundation
import UIKit
import WebKit

/// Native background chapter downloads (build 6, Excel order 2026-12-18).
///
/// The web layer owns the catalogue/queue UI and fetches the page list;
/// this manager owns the bytes. Page URLs handed over the
/// `inkmicDownloads` bridge are fetched by a background `URLSession`, so
/// iOS keeps downloading after the app is closed and relaunches us to
/// deliver finished files. Pages land in Application Support and are
/// served back to the reader over the `inkmic-dl://` scheme, so a
/// downloaded chapter reads with no network and no service worker.
///
/// Honest iOS limits: a background session is scheduled by the system —
/// on Low Power Mode / poor signal iOS may defer transfers, and if the
/// user force-quits the app from the app switcher iOS cancels background
/// tasks until the app is opened again (Apple-documented behaviour).
/// Queued records survive either way and resume on next launch.
final class DownloadManager: NSObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()
    static let sessionIdentifier = "app.inkmic.reader.background-downloads"
    static let scheme = "inkmic-dl"

    /// Called on the main queue with a JSON-ready state dictionary for
    /// one record whenever progress/status changes. Wired to the web
    /// view by the coordinator.
    var onEvent: (([String: Any]) -> Void)?
    /// Stored by the app delegate for background-session relaunch.
    var backgroundCompletionHandler: (() -> Void)?

    struct Page: Codable {
        var url: String
        var done: Bool = false
        var bytes: Int64 = 0
        var failed: Bool = false
    }

    struct Record: Codable {
        var id: String
        var status: String // queued|downloading|paused|error|done
        var pages: [Page]
        var error: String = ""
    }

    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private var liveBytes: [String: Int64] = [:] // task key -> bytes so far
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = true
        config.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
        loadManifest()
        // Reconnect to tasks iOS kept running while we were dead.
        _ = session
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let active = Set(tasks.compactMap { $0.taskDescription })
            self.lock.lock()
            var changed = false
            for (id, var record) in self.records where record.status == "downloading" {
                let pending = record.pages.enumerated().contains {
                    !$0.element.done && !active.contains(Self.taskKey(id: id, index: $0.offset))
                }
                if pending && tasks.isEmpty {
                    // Nothing survived (force-quit): requeue for resume.
                    record.status = "queued"
                    self.records[id] = record
                    changed = true
                }
            }
            self.lock.unlock()
            if changed { self.saveManifest() }
            self.resumeQueued()
        }
    }

    // MARK: - Storage

    private var rootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("InkmicDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var manifestURL: URL { rootDirectory.appendingPathComponent("manifest.json") }

    static func folderName(for id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func pageFile(id: String, index: Int) -> URL {
        rootDirectory
            .appendingPathComponent(Self.folderName(for: id), isDirectory: true)
            .appendingPathComponent("\(index).img")
    }

    private func resumeDataFile(id: String, index: Int) -> URL {
        rootDirectory
            .appendingPathComponent(Self.folderName(for: id), isDirectory: true)
            .appendingPathComponent("\(index).resume")
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([String: Record].self, from: data)
        else { return }
        records = decoded
        // Trust the files, not the flags (same repair rule as the web).
        for (id, var record) in records {
            var changed = false
            for index in record.pages.indices {
                let exists = FileManager.default.fileExists(atPath: pageFile(id: id, index: index).path)
                if exists != record.pages[index].done {
                    record.pages[index].done = exists
                    if exists {
                        let size = (try? FileManager.default.attributesOfItem(
                            atPath: pageFile(id: id, index: index).path)[.size] as? NSNumber)??.int64Value ?? 0
                        record.pages[index].bytes = size
                    }
                    changed = true
                }
            }
            if record.status == "done" && record.pages.contains(where: { !$0.done }) {
                record.status = "error"
                record.error = "some pages are missing from storage"
                changed = true
            }
            if changed { records[id] = record }
        }
    }

    private func saveManifest() {
        lock.lock()
        let snapshot = records
        lock.unlock()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }

    // MARK: - Bridge API

    /// Handles one bridge message; returns state to push to the web.
    func handle(action: String, id: String, urls: [String]) {
        switch action {
        case "enqueue":
            enqueue(id: id, urls: urls)
        case "pause":
            pause(id: id)
        case "resume":
            resume(id: id)
        case "cancel", "delete":
            delete(id: id)
        case "state":
            emitAll()
        default:
            break
        }
    }

    private func enqueue(id: String, urls: [String]) {
        guard !id.isEmpty, !urls.isEmpty else { return }
        lock.lock()
        var record = records[id] ?? Record(id: id, status: "queued", pages: [])
        if record.pages.count != urls.count {
            // Page list changed (signed URLs refreshed): keep finished
            // pages, adopt fresh URLs for the rest.
            let old = record.pages
            record.pages = urls.enumerated().map { index, url in
                if index < old.count, old[index].done {
                    return Page(url: old[index].url, done: true, bytes: old[index].bytes)
                }
                return Page(url: url)
            }
        } else {
            for index in urls.indices where !record.pages[index].done {
                record.pages[index].url = urls[index]
                record.pages[index].failed = false
            }
        }
        record.status = record.pages.allSatisfy(\.done) ? "done" : "downloading"
        record.error = ""
        records[id] = record
        lock.unlock()
        saveManifest()
        startTasks(id: id)
        emit(id: id)
    }

    private func startTasks(id: String) {
        lock.lock()
        guard let record = records[id], record.status == "downloading" else {
            lock.unlock()
            return
        }
        let pending = record.pages.enumerated().filter { !$0.element.done }
        lock.unlock()
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let active = Set(tasks.compactMap { $0.taskDescription })
            for (index, page) in pending {
                let key = Self.taskKey(id: id, index: index)
                if active.contains(key) { continue }
                let task: URLSessionDownloadTask
                if let resumeData = try? Data(contentsOf: self.resumeDataFile(id: id, index: index)),
                   !resumeData.isEmpty {
                    task = self.session.downloadTask(withResumeData: resumeData)
                } else if let url = URL(string: page.url) {
                    var request = URLRequest(url: url)
                    request.setValue("Inkmic/1.0", forHTTPHeaderField: "User-Agent")
                    task = self.session.downloadTask(with: request)
                } else {
                    self.markFailed(id: id, index: index, message: "bad page URL")
                    continue
                }
                task.taskDescription = key
                task.resume()
            }
        }
    }

    private func pause(id: String) {
        lock.lock()
        guard var record = records[id],
              record.status == "downloading" || record.status == "queued" else {
            lock.unlock()
            return
        }
        record.status = "paused"
        records[id] = record
        lock.unlock()
        saveManifest()
        session.getAllTasks { tasks in
            for task in tasks where Self.id(fromTaskKey: task.taskDescription ?? "") == id {
                guard let download = task as? URLSessionDownloadTask,
                      let index = Self.index(fromTaskKey: task.taskDescription ?? "")
                else { continue }
                download.cancel(byProducingResumeData: { [weak self] data in
                    guard let self, let data, !data.isEmpty else { return }
                    let file = self.resumeDataFile(id: id, index: index)
                    try? FileManager.default.createDirectory(
                        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: file, options: .atomic)
                })
            }
        }
        emit(id: id)
    }

    private func resume(id: String) {
        lock.lock()
        guard var record = records[id], record.status != "done" else {
            lock.unlock()
            return
        }
        record.status = "downloading"
        record.error = ""
        for index in record.pages.indices { record.pages[index].failed = false }
        records[id] = record
        lock.unlock()
        saveManifest()
        startTasks(id: id)
        emit(id: id)
    }

    private func delete(id: String) {
        lock.lock()
        records.removeValue(forKey: id)
        lock.unlock()
        saveManifest()
        session.getAllTasks { tasks in
            tasks.filter { Self.id(fromTaskKey: $0.taskDescription ?? "") == id }
                .forEach { $0.cancel() }
        }
        try? FileManager.default.removeItem(
            at: rootDirectory.appendingPathComponent(Self.folderName(for: id)))
        emitDeleted(id: id)
    }

    private func resumeQueued() {
        lock.lock()
        let queued = records.values.filter { $0.status == "queued" }.map(\.id)
        for id in queued { records[id]?.status = "downloading" }
        lock.unlock()
        if !queued.isEmpty { saveManifest() }
        queued.forEach { startTasks(id: $0) }
    }

    // MARK: - Task keys

    static func taskKey(id: String, index: Int) -> String {
        let encoded = Data(id.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(encoded)|\(index)"
    }

    static func id(fromTaskKey key: String) -> String? {
        guard let encoded = key.split(separator: "|").first else { return nil }
        var base64 = String(encoded)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func index(fromTaskKey key: String) -> Int? {
        key.split(separator: "|").last.flatMap { Int($0) }
    }

    // MARK: - State events

    private func stateDictionary(for record: Record) -> [String: Any] {
        let donePages = record.pages.map(\.done)
        let pageBytes = record.pages.map { Int($0.bytes) }
        return [
            "id": record.id,
            "status": record.status,
            "donePages": donePages,
            "pageBytes": pageBytes,
            "bytes": pageBytes.reduce(0, +),
            "total": record.pages.count,
            "error": record.error,
            "native": true
        ]
    }

    private func emit(id: String) {
        lock.lock()
        let record = records[id]
        lock.unlock()
        guard let record else { return }
        let payload = stateDictionary(for: record)
        DispatchQueue.main.async { [weak self] in self?.onEvent?(payload) }
    }

    private func emitDeleted(id: String) {
        let payload: [String: Any] = ["id": id, "status": "deleted", "native": true]
        DispatchQueue.main.async { [weak self] in self?.onEvent?(payload) }
    }

    func emitAll() {
        lock.lock()
        let all = Array(records.values)
        lock.unlock()
        for record in all {
            let payload = stateDictionary(for: record)
            DispatchQueue.main.async { [weak self] in self?.onEvent?(payload) }
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription,
              let id = Self.id(fromTaskKey: key) else { return }
        lock.lock()
        let previous = liveBytes[key] ?? 0
        liveBytes[key] = totalBytesWritten
        lock.unlock()
        // Throttle: only push progress on ~256KB steps per page.
        if totalBytesWritten - previous >= 262_144 || previous == 0 {
            emit(id: id)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription,
              let id = Self.id(fromTaskKey: key),
              let index = Self.index(fromTaskKey: key) else { return }
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            markFailed(id: id, index: index, message: "server answered \(http.statusCode)")
            return
        }
        let destination = pageFile(id: id, index: index)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            markFailed(id: id, index: index, message: "could not save page")
            return
        }
        try? FileManager.default.removeItem(at: resumeDataFile(id: id, index: index))
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size]
            as? NSNumber)??.int64Value ?? 0
        lock.lock()
        liveBytes.removeValue(forKey: key)
        if var record = records[id], index < record.pages.count {
            record.pages[index].done = true
            record.pages[index].bytes = size
            record.pages[index].failed = false
            settle(&record)
            records[id] = record
        }
        lock.unlock()
        saveManifest()
        emit(id: id)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error,
              let key = task.taskDescription,
              let id = Self.id(fromTaskKey: key),
              let index = Self.index(fromTaskKey: key) else { return }
        let nsError = error as NSError
        // Paused/cancelled by us: not a failure.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            if let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
               !resumeData.isEmpty {
                let file = resumeDataFile(id: id, index: index)
                try? FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? resumeData.write(to: file, options: .atomic)
            }
            return
        }
        markFailed(id: id, index: index, message: nsError.localizedDescription)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }

    private func markFailed(id: String, index: Int, message: String) {
        lock.lock()
        if var record = records[id], index < record.pages.count {
            record.pages[index].failed = true
            record.error = message
            settle(&record)
            records[id] = record
        }
        lock.unlock()
        saveManifest()
        emit(id: id)
    }

    /// Terminal status once every page is done or failed.
    private func settle(_ record: inout Record) {
        guard record.status == "downloading" else { return }
        if record.pages.allSatisfy(\.done) {
            record.status = "done"
            record.error = ""
        } else if record.pages.allSatisfy({ $0.done || $0.failed }) {
            let failed = record.pages.filter(\.failed).count
            record.status = "error"
            record.error = "\(failed) \(failed == 1 ? "page" : "pages") failed"
        }
    }
}

/// Serves downloaded pages to the web reader: inkmic-dl://page/<id>/<index>
/// where <id> is the base64url record id (same encoding as task keys).
final class DownloadSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.host == "page" else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2,
              let id = DownloadManager.id(fromTaskKey: "\(parts[0])|0"),
              let index = Int(parts[1]) else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let file = DownloadManager.shared.pageFile(id: id, index: index)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": Self.mimeType(for: data),
                "Content-Length": "\(data.count)",
                "Cache-Control": "no-store",
                "Access-Control-Allow-Origin": "*"
            ])!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    static func mimeType(for data: Data) -> String {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if head.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if head.count >= 12, head[0..<4] == [0x52, 0x49, 0x46, 0x46],
           head[8..<12] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return "application/octet-stream"
    }
}
