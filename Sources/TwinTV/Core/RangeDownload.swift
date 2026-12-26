import Foundation

enum DownloadSpace {
    struct Full: LocalizedError, Sendable {
        var errorDescription: String? { "磁盘空间不足。已保留下载进度，请腾出空间后继续。" }
    }

    static func sum(_ a: Int64, _ b: Int64) -> Int64 {
        let (total, overflow) = max(0, a).addingReportingOverflow(max(0, b))
        return overflow ? Int64.max : total
    }

    static func available(at folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func check(_ needed: Int64, available: Int64?) throws {
        if let available, needed > max(0, available) { throw Full() }
    }

    static func isFull(_ error: Error) -> Bool {
        if error is Full { return true }
        var current: NSError? = error as NSError
        for _ in 0..<4 {
            guard let value = current else { break }
            if value.domain == NSCocoaErrorDomain && value.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
            if value.domain == NSPOSIXErrorDomain && value.code == Int(ENOSPC) { return true }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    static func message(for error: Error) -> String {
        isFull(error) ? Full().localizedDescription : error.twinUserMessage
    }
}

/// Validate Content-Range before touching the local file. A 416 status alone cannot
/// distinguish a complete file from one whose remote representation changed.
struct DownloadResponse: Equatable {
    var offset: Int64
    var total: Int64
    var complete = false

    struct InvalidRange: LocalizedError, Sendable {
        var errorDescription: String? { "服务器返回的续传范围不匹配，请重新下载。" }
    }

    static func parse(_ response: HTTPURLResponse, existing: Int64) throws -> Self {
        let length = response.expectedContentLength
        let range = response.value(forHTTPHeaderField: "Content-Range")?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if response.statusCode == 416 {
            guard existing > 0, range == "bytes */\(existing)" else { throw InvalidRange() }
            return .init(offset: existing, total: existing, complete: true)
        }
        let mime = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard !mime.hasPrefix("text/"), !mime.contains("json"), !mime.contains("xml") else {
            throw DownloadManager.DownloadError(message: "下载地址未返回媒体文件，请刷新后重试。")
        }
        switch response.statusCode {
        case 200:
            guard length != 0 else { throw InvalidRange() }
            return .init(offset: 0, total: max(0, length))
        case 206:
            let pieces = range.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
            guard range.hasPrefix("bytes "), pieces.count == 2, let size = Int64(pieces[1]), size > 0 else {
                throw InvalidRange()
            }
            let bounds = pieces[0].split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let first = Int64(bounds[0]), let last = Int64(bounds[1]),
                  first >= 0, first == existing, first <= last, last < size,
                  length < 0 || last - first + 1 == length else { throw InvalidRange() }
            return .init(offset: first, total: size)
        default:
            throw DownloadManager.DownloadError(message: "服务器拒绝了下载（HTTP \(response.statusCode)）")
        }
    }
}

/// A serial URLSession delegate owns each partial file until its final callback.
final class RangeDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private let freeSpace: @Sendable (URL) -> Int64?
    private var continuation: CheckedContinuation<Void, Error>?
    private let lock = NSLock()
    private var handle: FileHandle?
    private var written: Int64
    private var total: Int64 = 0
    private var failure: Error?
    private var lastReport = Date.distantPast
    private var complete = false

    private init(destination: URL, offset: Int64, freeSpace: @escaping @Sendable (URL) -> Int64?,
                 progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.written = offset
        self.freeSpace = freeSpace
        self.progress = progress
    }

    static func run(_ request: URLRequest, to destination: URL,
                    configuration: URLSessionConfiguration = NetClient.configuration(.download),
                    freeSpace: @escaping @Sendable (URL) -> Int64? = { DownloadSpace.available(at: $0) },
                    progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
        if let attrs, attrs[.type] as? FileAttributeType != .typeRegular {
            throw DownloadManager.DownloadError(message: "无法安全写入下载分片，请检查下载目录。")
        }
        let existing = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        for offset in existing > 0 ? [existing, 0] : [0] {
            try Task.checkCancellation()
            var request = request
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.setValue(offset > 0 ? "bytes=\(offset)-" : nil, forHTTPHeaderField: "Range")
            let delegate = RangeDownload(destination: destination, offset: offset, freeSpace: freeSpace, progress: progress)
            do {
                try await delegate.transfer(request, configuration: configuration)
                try Task.checkCancellation()
                return
            } catch is DownloadResponse.InvalidRange where offset > 0 {
                // One clean retry. Keep the original partial until the new response is accepted.
                continue
            }
        }
    }

    private func transfer(_ request: URLRequest, configuration: URLSessionConfiguration) async throws {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.withLock { continuation = cont }
                if Task.isCancelled { task.cancel() }
                else { task.resume() }
            }
        } onCancel: {
            // A suspended task may immediately call didComplete on cancellation.
            // Let the operation above handle cancellation that predates registration.
            if lock.withLock({ continuation != nil }) { task.cancel() }
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        var result = result
        do { try handle?.close() } catch { result = .failure(error) }
        handle = nil
        let cont = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        cont?.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let plan = try DownloadResponse.parse(http, existing: written)
            total = plan.total
            if plan.complete {
                complete = true
                completionHandler(.cancel)
                return
            }
            try DownloadSpace.check(max(0, total - written), available: freeSpace(destination.deletingLastPathComponent()))
            if !FileManager.default.fileExists(atPath: destination.path) {
                try Data().write(to: destination, options: .withoutOverwriting)
            }
            let file = try FileHandle(forWritingTo: destination)
            handle = file
            if plan.offset == 0 { try file.truncate(atOffset: 0) }
            guard try file.seekToEnd() == UInt64(plan.offset) else { throw DownloadResponse.InvalidRange() }
            written = plan.offset
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle, failure == nil else { return }
        do {
            guard total == 0 || Int64(data.count) <= total - written else { throw DownloadResponse.InvalidRange() }
            try handle.write(contentsOf: data)
            written += Int64(data.count)
        } catch {
            failure = error
            dataTask.cancel()
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.25 else { return }
        lastReport = now
        progress(written, max(total, written))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let failure { finish(.failure(failure)) }
        else if let error, !complete {
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
        } else if written == 0 || (total > 0 && written != total) {
            finish(.failure(DownloadManager.DownloadError(message: "连接中断，可继续下载")))
        } else {
            progress(written, written)
            finish(.success(()))
        }
    }
}
