import Foundation
import Testing
@testable import TwinTV

// MARK: - Programmable URLProtocol Stub

private final class ResilienceStubProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest, Int) -> Result<(Int, [String: String], Data), Error>

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]
    private nonisolated(unsafe) static var counts: [String: Int] = [:]

    static func register(host: String, handler: @escaping Handler) {
        lock.lock()
        handlers[host] = handler
        counts[host] = 0
        lock.unlock()
    }

    static func unregister(host: String) {
        lock.lock()
        handlers.removeValue(forKey: host)
        counts.removeValue(forKey: host)
        lock.unlock()
    }

    static func attemptCount(for host: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[host] ?? 0
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        lock.lock()
        let exists = handlers[host] != nil
        lock.unlock()
        return exists
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        let next = (Self.counts[host] ?? 0) + 1
        Self.counts[host] = next
        let handler = Self.handlers[host]
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        switch handler(request, next) {
        case .success(let (status, headers, body)):
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func mutate(_ body: (inout T) -> Void) {
        lock.lock()
        body(&value)
        lock.unlock()
    }
}

private func makeStubSession() -> URLSession {
    let config = NetClient.configuration(.api)
    config.protocolClasses = [ResilienceStubProtocol.self]
    return URLSession(configuration: config)
}

@Suite struct DataResilienceTests {

    // MARK: - 1. Retry, Retry-After & Non-Retry

    @Test("GET 遇到 503/502 临时故障按有界退避重试并在第 3 次成功")
    func getRetriesTransient5xxAndSucceeds() async throws {
        let host = "retry-5xx-\(UUID().uuidString.lowercased()).test"
        defer { ResilienceStubProtocol.unregister(host: host) }

        ResilienceStubProtocol.register(host: host) { _, attempt in
            switch attempt {
            case 1: return .success((503, [:], Data("busy".utf8)))
            case 2: return .success((502, [:], Data("bad gateway".utf8)))
            default: return .success((200, [:], Data("ok".utf8)))
            }
        }

        let delays = LockedBox<[TimeInterval]>([])
        let req = URLRequest(url: URL(string: "https://\(host)/meta")!)
        let policy = NetClient.RetryPolicy(maxRetries: 2, baseDelay: 0.5, maxDelay: 4.0, maxRetryAfter: 8.0, jitterFraction: 0)
        let (data, http) = try await NetClient.response(req, on: makeStubSession(), retry: policy) { delay in
            delays.mutate { $0.append(delay) }
        }

        #expect(http.statusCode == 200)
        #expect(data == Data("ok".utf8))
        #expect(ResilienceStubProtocol.attemptCount(for: host) == 3)
        #expect(delays.get() == [0.5, 1.0])
    }

    @Test("GET 遇到 429 遵守 Retry-After 并限制上限")
    func getRespectsAndCapsRetryAfter() async throws {
        let host = "retry-429-\(UUID().uuidString.lowercased()).test"
        defer { ResilienceStubProtocol.unregister(host: host) }

        ResilienceStubProtocol.register(host: host) { _, attempt in
            switch attempt {
            case 1: return .success((429, ["Retry-After": "2.5"], Data()))
            case 2: return .success((429, ["Retry-After": "120"], Data()))
            default: return .success((200, [:], Data("recovered".utf8)))
            }
        }

        let delays = LockedBox<[TimeInterval]>([])
        let req = URLRequest(url: URL(string: "https://\(host)/rate")!)
        let policy = NetClient.RetryPolicy(maxRetries: 2, baseDelay: 0.4, maxDelay: 5.0, maxRetryAfter: 6.0, jitterFraction: 0)
        let (data, http) = try await NetClient.response(req, on: makeStubSession(), retry: policy) { delay in
            delays.mutate { $0.append(delay) }
        }

        #expect(http.statusCode == 200)
        #expect(data == Data("recovered".utf8))
        #expect(delays.get() == [2.5, 6.0])
    }

    @Test("parseRetryAfter 支持秒数与 RFC 1123 HTTP 日期")
    func parseRetryAfterFormats() {
        let url = URL(string: "https://example.test/api")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let numeric = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "3"])!
        #expect(NetClient.parseRetryAfter(numeric, now: now) == 3)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let futureHeader = formatter.string(from: now.addingTimeInterval(5))
        let httpDate = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": futureHeader])!
        let parsed = NetClient.parseRetryAfter(httpDate, now: now)
        #expect(parsed != nil && abs(parsed! - 5) < 0.01)
    }

    @Test("GET 遇到临时 URLError（超时/断连）会重试，POST 与 401/403/404 绝不重试")
    func retryBoundariesForTransportAndNonRetryableRequests() async throws {
        // 1) GET 超时后恢复
        let timeoutHost = "retry-timeout-\(UUID().uuidString.lowercased()).test"
        defer { ResilienceStubProtocol.unregister(host: timeoutHost) }
        ResilienceStubProtocol.register(host: timeoutHost) { _, attempt in
            attempt == 1 ? .failure(URLError(.timedOut)) : .success((200, [:], Data("after-timeout".utf8)))
        }
        let (timeoutData, _) = try await NetClient.response(
            URLRequest(url: URL(string: "https://\(timeoutHost)/t")!),
            on: makeStubSession(),
            retry: .default,
            sleep: { _ in }
        )
        #expect(timeoutData == Data("after-timeout".utf8))
        #expect(ResilienceStubProtocol.attemptCount(for: timeoutHost) == 2)

        // 2) POST 遇到 503 绝不重试
        let postHost = "no-retry-post-\(UUID().uuidString.lowercased()).test"
        defer { ResilienceStubProtocol.unregister(host: postHost) }
        ResilienceStubProtocol.register(host: postHost) { _, _ in
            .success((503, [:], Data("unavailable".utf8)))
        }
        var postReq = URLRequest(url: URL(string: "https://\(postHost)/write")!)
        postReq.httpMethod = "POST"
        let (_, postResp) = try await NetClient.response(postReq, on: makeStubSession(), retry: .default, sleep: { _ in })
        #expect(postResp.statusCode == 503)
        #expect(ResilienceStubProtocol.attemptCount(for: postHost) == 1)

        // 3) GET 遇到 401 / 403 / 404 绝不重试
        for status in [401, 403, 404] {
            let host = "no-retry-\(status)-\(UUID().uuidString.lowercased()).test"
            defer { ResilienceStubProtocol.unregister(host: host) }
            ResilienceStubProtocol.register(host: host) { _, _ in
                .success((status, [:], Data()))
            }
            let (_, resp) = try await NetClient.response(
                URLRequest(url: URL(string: "https://\(host)/p")!),
                on: makeStubSession(),
                retry: .default,
                sleep: { _ in }
            )
            #expect(resp.statusCode == status)
            #expect(ResilienceStubProtocol.attemptCount(for: host) == 1)
        }
    }

    // MARK: - 2. Error Classification & User Messages

    @Test("AppError 准确分类并输出清晰中文提示（离线/超时/限流风控/登录/5xx）")
    func errorClassificationAndUserMessages() {
        let offline = URLError(.notConnectedToInternet)
        #expect(offline.twinErrorCategory == .offline)
        #expect(offline.twinUserMessage.contains("无网络连接"))

        let timeout = URLError(.timedOut)
        #expect(timeout.twinErrorCategory == .timeout)
        #expect(timeout.twinUserMessage.contains("超时"))

        let lost = URLError(.networkConnectionLost)
        #expect(lost.twinErrorCategory == .network)
        #expect(lost.twinUserMessage.contains("中断"))

        for code in [429, -352, -412] {
            let err = BiliError(message: "risk", code: code)
            #expect(err.twinErrorCategory == .rateLimited)
            #expect(err.twinUserMessage.contains("风控") || err.twinUserMessage.contains("频繁"))
        }

        let authEmpty = BiliError(message: "", code: -101)
        #expect(authEmpty.twinErrorCategory == .authRequired)
        #expect(authEmpty.twinUserMessage.contains("登录"))

        let authHTTP = BiliError(message: "Network error. [Status code: 401 ]", code: 401)
        #expect(authHTTP.twinErrorCategory == .authRequired)
        #expect(authHTTP.twinUserMessage.contains("登录"))

        let server503 = BiliError(message: "Network error. [Status code: 503 ]", code: 503)
        #expect(server503.twinErrorCategory == .serverError)
        #expect(server503.twinUserMessage.contains("服务端临时故障"))
        #expect(server503.twinUserMessage.contains("503"))

        let serverNeg504 = BiliError(message: "timeout", code: -504)
        #expect(serverNeg504.twinErrorCategory == .serverError)
        #expect(serverNeg504.twinUserMessage.contains("504"))

        #expect(CancellationError().twinErrorCategory == .cancelled)
        #expect(URLError(.cancelled).twinErrorCategory == .cancelled)
    }

    // MARK: - 3. ResponseCache (TTL, LRU, Invalidation) + BiliHTTP opt-in caching

    @Test("ResponseCache 支持 TTL 过期、容量上限 LRU 淘汰与前缀失效")
    func responseCacheTTLLRUAndInvalidation() async {
        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 1_000))
        let cache = ResponseCache(maxEntries: 2, now: { clock.get() })

        await cache.set("https://api.test/a", data: Data("A".utf8), ttl: 10)
        await cache.set("https://api.test/b", data: Data("B".utf8), ttl: 10)
        #expect(await cache.count == 2)

        // 访问 a 刷新 LRU 顺序，使 b 成为最久未访问项
        #expect(await cache.get("https://api.test/a") == Data("A".utf8))
        await cache.set("https://api.test/c", data: Data("C".utf8), ttl: 10)
        #expect(await cache.get("https://api.test/b") == nil)
        #expect(await cache.get("https://api.test/a") == Data("A".utf8))
        #expect(await cache.get("https://api.test/c") == Data("C".utf8))

        // 前缀失效
        await cache.set("https://other.test/x", data: Data("X".utf8), ttl: 10)
        await cache.invalidate(prefix: "https://api.test/")
        #expect(await cache.get("https://api.test/a") == nil)
        #expect(await cache.get("https://api.test/c") == nil)
        #expect(await cache.get("https://other.test/x") == Data("X".utf8))

        // TTL 过期
        clock.mutate { $0 = $0.addingTimeInterval(11) }
        #expect(await cache.get("https://other.test/x") == nil)
        #expect(await cache.count == 0)

        // ttl <= 0 不写入
        await cache.set("https://api.test/zero", data: Data("Z".utf8), ttl: 0)
        #expect(await cache.get("https://api.test/zero") == nil)
    }

    @Test("BiliHTTP 按需缓存成功 GET 元数据、不缓存业务错误，且支持前缀失效")
    func biliHTTPCachingAndNonRetryPost() async throws {
        struct Payload: Decodable, Sendable, Equatable { let name: String }

        let host = "bili-cache-\(UUID().uuidString.lowercased()).test"
        defer { ResilienceStubProtocol.unregister(host: host) }

        ResilienceStubProtocol.register(host: host) { req, attempt in
            if req.httpMethod == "POST" {
                return .success((503, [:], Data()))
            }
            if req.url?.path == "/risk" {
                return .success((200, [:], Data(#"{"code":-352,"message":"风控校验失败"}"#.utf8)))
            }
            return .success((200, [:], Data(#"{"code":0,"data":{"name":"v\#(attempt)"}}"#.utf8)))
        }

        let http = BiliHTTP(
            session: makeStubSession(),
            retryPolicy: NetClient.RetryPolicy(maxRetries: 2, baseDelay: 0.001, maxDelay: 0.01, maxRetryAfter: 0.01, jitterFraction: 0),
            cache: ResponseCache(maxEntries: 16)
        )

        let url = "https://\(host)/card"
        let first: Payload = try await http.getResult(url, [("mid", "42")], cacheTTL: 60)
        let second: Payload = try await http.getResult(url, [("mid", "42")], cacheTTL: 60)
        #expect(first == Payload(name: "v1"))
        #expect(second == Payload(name: "v1"))
        #expect(ResilienceStubProtocol.attemptCount(for: host) == 1)

        // 前缀失效后重新请求
        await http.invalidateCache(prefix: url)
        let third: Payload = try await http.getResult(url, [("mid", "42")], cacheTTL: 60)
        #expect(third == Payload(name: "v2"))
        #expect(ResilienceStubProtocol.attemptCount(for: host) == 2)

        // 业务错误 -352 不进入缓存
        let riskURL = "https://\(host)/risk"
        await #expect(throws: BiliError.self) {
            let _: Payload = try await http.getResult(riskURL, cacheTTL: 60)
        }
        await #expect(throws: BiliError.self) {
            let _: Payload = try await http.getResult(riskURL, cacheTTL: 60)
        }
        #expect(ResilienceStubProtocol.attemptCount(for: host) == 4)

        // postForm 遇到 503 不重试
        await #expect(throws: BiliError.self) {
            try await http.postForm("https://\(host)/like", [("bvid", "BV1xx")])
        }
        #expect(ResilienceStubProtocol.attemptCount(for: host) == 5)
    }

    // MARK: - 4. AtomicJSONStore & Store Corruption Recovery

    @Test("AtomicJSONStore 原子写盘、损坏文件备份（最多 1 份）并干净恢复默认值")
    func atomicJSONStoreSaveAndCorruptRecovery() throws {
        struct Sample: Codable, Equatable, Sendable { var title: String; var count: Int }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("twintv-atomic-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("nested/state.json")

        // 1) 不存在时返回默认值，不报错
        let missing = AtomicJSONStore.load(Sample.self, from: file, default: Sample(title: "init", count: 0))
        #expect(missing.value == Sample(title: "init", count: 0))
        #expect(!missing.recoveredFromCorruption)
        #expect(missing.corruptBackupURL == nil)

        // 2) 原子写入并读回
        try AtomicJSONStore.save(Sample(title: "saved", count: 7), to: file)
        let loaded = AtomicJSONStore.load(Sample.self, from: file, default: Sample(title: "init", count: 0))
        #expect(loaded.value == Sample(title: "saved", count: 7))
        #expect(!loaded.recoveredFromCorruption)

        // 3) 写入损坏 JSON -> 备份到 *.corrupt 并恢复默认值
        try Data("{broken-json-1".utf8).write(to: file)
        let firstRecovery = AtomicJSONStore.load(Sample.self, from: file, default: Sample(title: "default", count: 0))
        #expect(firstRecovery.value == Sample(title: "default", count: 0))
        #expect(firstRecovery.recoveredFromCorruption)
        let backupURL = AtomicJSONStore.corruptBackupURL(for: file)
        #expect(firstRecovery.corruptBackupURL == backupURL)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: backupURL) == Data("{broken-json-1".utf8))

        // 4) 再次损坏 -> 覆盖旧的 *.corrupt，只保留 1 份备份
        try Data("{broken-json-2".utf8).write(to: file)
        let secondRecovery = AtomicJSONStore.load(Sample.self, from: file, default: Sample(title: "default", count: 0))
        #expect(secondRecovery.recoveredFromCorruption)
        #expect(try Data(contentsOf: backupURL) == Data("{broken-json-2".utf8))
        let siblings = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let corruptFiles = siblings.filter { $0.lastPathComponent.hasSuffix(".corrupt") }
        #expect(corruptFiles.count == 1)
    }

    @Test("PlayQueueStore、BookmarkStore、InterestStore 与 DownloadManager 均能从损坏文件安全恢复")
    @MainActor
    func localStoresRecoverFromCorruptFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("twintv-stores-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let queueURL = dir.appendingPathComponent("play-queue.json")
        let bookmarkURL = dir.appendingPathComponent("bookmarks.json")
        let interestURL = dir.appendingPathComponent("interest-log.json")
        let downloadsURL = dir.appendingPathComponent("downloads.json")
        let partialDir = dir.appendingPathComponent("partials", isDirectory: true)

        for url in [queueURL, bookmarkURL, interestURL, downloadsURL] {
            try Data("<<<corrupt>>>".utf8).write(to: url)
        }

        let queue = PlayQueueStore(storageURL: queueURL)
        #expect(queue.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: AtomicJSONStore.corruptBackupURL(for: queueURL).path))

        let bookmarks = BookmarkStore(storageURL: bookmarkURL)
        #expect(bookmarks.all.isEmpty)
        #expect(FileManager.default.fileExists(atPath: AtomicJSONStore.corruptBackupURL(for: bookmarkURL).path))

        let interest = InterestStore(storageURL: interestURL)
        #expect(interest.events(.bilibili).isEmpty)
        #expect(FileManager.default.fileExists(atPath: AtomicJSONStore.corruptBackupURL(for: interestURL).path))

        let downloads = DownloadManager(storeURL: downloadsURL, partialDirectory: partialDir) { _, _, _ in
            DownloadManager.Result(file: dir.appendingPathComponent("out.mp4"), quality: "1080P", bytes: 1)
        }
        #expect(downloads.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: AtomicJSONStore.corruptBackupURL(for: downloadsURL).path))
    }
}
