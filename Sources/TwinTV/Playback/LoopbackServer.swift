import Foundation
import Network

/// 本机 HTTP 转发服务器（只监听 127.0.0.1）。
///
/// 为什么需要它：B 站 CDN 要求请求带 Referer 且拒绝 AVPlayer 自己的 UA（AppleCoreMedia），实测两者缺一即 403；
/// AVPlayer 没有公开接口给 HLS 分段请求加请求头。所以播放列表指向本机，分段请求由这里加上正确的头转给 CDN。
///
/// - 播放列表：内存里的文本，按路径直接返回。
/// - 分段：`/t/<序号>` 对应一路流的上游地址列表（主地址 + 备用地址）。AVPlayer 的 Range 头原样转给 CDN，
///   CDN 的数据边收边写回 AVPlayer，不整段缓存，起播和 seek 只等首包。主地址在发出任何数据前失败时换备用地址。
///
/// 线程：所有状态只在 `queue` 上读写；上游回调也被投递到 `queue`。owner 是 `PlaybackSession`，
/// 它在换视频或关闭播放页时调用 `stop()`，取消监听、全部连接与上游请求。
final class LoopbackServer: @unchecked Sendable {
    /// 一次请求处理完后的回调；参数表示连接能否继续复用（keep-alive）。
    typealias Done = @Sendable (Bool) -> Void

    private static let headerEnd = Data("\r\n\r\n".utf8)
    private let queue = DispatchQueue(label: "twintv.loopback", qos: .userInitiated)
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    /// 每条连接当前正在进行的上游请求 ID：客户端提前断开（seek / 换清晰度 / 关播放器）时立刻取消上游，避免白下剩余分段。
    private var activeTasks: [ObjectIdentifier: Int] = [:]
    /// 每条连接的读缓冲与是否正在处理请求：保持单条 receive 循环常驻，这样在等待慢速上游时也能立刻收到客户端的 FIN/RST。
    private var connBuffers: [ObjectIdentifier: Data] = [:]
    private var connBusy: Set<ObjectIdentifier> = []
    private var playlists: [String: String]
    private var tracks: [String: [URL]]
    private let upstreamHeaders: [String: String]
    private let upstream: UpstreamSession
    /// 通用转发模式（直播）：其余路径原样转给这个源站；`/__h/<host>/...` 转给指定主机。
    /// 直播的 m3u8 会不断更新，不能预先生成，只能逐个请求转发；m3u8 里的绝对地址改写成本机地址。
    private let origin: URL?
    /// 需要旁路读取数据的路径（杜比视界档）：每次完整的 Range 响应（初始化段或分段）交给回调。
    private let taps: [String: @Sendable (Data) -> Void]
    /// 按需生成的文本（翻译字幕分段）：请求到达时才计算，算完再回应。
    private let dynamic: [String: @Sendable () async -> String]
    private(set) var port: UInt16 = 0

    init(
        playlists: [String: String], tracks: [String: [URL]], upstreamHeaders: [String: String], origin: URL? = nil,
        taps: [String: @Sendable (Data) -> Void] = [:], dynamic: [String: @Sendable () async -> String] = [:],
        upstream: UpstreamSession = UpstreamSession()
    ) {
        self.taps = taps
        self.dynamic = dynamic
        self.playlists = playlists
        self.tracks = tracks
        self.upstreamHeaders = upstreamHeaders
        self.origin = origin
        self.upstream = upstream
    }

    func start() async throws -> UInt16 {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        self.listener = listener
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            // 状态回调可能多次触发，continuation 只能 resume 一次；回调都在 queue 上，标志不需要加锁。
            let resumed = ProxyState()
            listener.stateUpdateHandler = { [weak self] state in
                guard !resumed.sentHead else { return }
                switch state {
                case .ready:
                    resumed.sentHead = true
                    let port = listener.port?.rawValue ?? 0
                    self?.port = port
                    cont.resume(returning: port)
                case .failed(let error):
                    resumed.sentHead = true
                    cont.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            for conn in connections.values { conn.cancel() }
            connections.removeAll()
            activeTasks.removeAll()
            connBuffers.removeAll()
            connBusy.removeAll()
            upstream.invalidate()
        }
    }

    func baseURL() -> String { "http://127.0.0.1:\(port)" }

    // MARK: - 连接

    private func accept(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        connections[key] = conn
        connBuffers[key] = Data()
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.queue.async {
                    self.connections[key] = nil
                    self.connBuffers[key] = nil
                    self.connBusy.remove(key)
                    if let taskID = self.activeTasks.removeValue(forKey: key) {
                        self.upstream.cancel(taskID)
                    }
                }
            default: break
            }
        }
        conn.start(queue: queue)
        receiveNext(conn, key: key)
    }

    /// 持续接收：一边解析请求，一边在响应流式转发期间监听对端关闭（FIN/RST）。
    private func receiveNext(_ conn: NWConnection, key: ObjectIdentifier) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.connections[key] != nil else { return }
            if let data, !data.isEmpty {
                self.connBuffers[key, default: Data()].append(data)
            }
            if isComplete || error != nil || (self.connBuffers[key]?.count ?? 0) > 64 * 1024 {
                conn.cancel()
                return
            }
            self.drainBuffer(conn, key: key)
            if self.connections[key] != nil {
                self.receiveNext(conn, key: key)
            }
        }
    }

    /// 如果当前空闲且缓冲里已有完整请求头，就取出来处理；处理完再检查缓冲（支持 keep-alive 与管线化）。
    private func drainBuffer(_ conn: NWConnection, key: ObjectIdentifier) {
        guard !connBusy.contains(key), let buffer = connBuffers[key],
            let end = buffer.range(of: Self.headerEnd)
        else { return }
        let head = buffer[buffer.startIndex..<end.lowerBound]
        if end.upperBound == buffer.endIndex {
            connBuffers[key]?.removeAll(keepingCapacity: true)
        } else {
            connBuffers[key] = Data(buffer[end.upperBound...])
        }
        guard let request = HTTPRequestHead(String(decoding: head, as: UTF8.self)) else {
            conn.cancel()
            return
        }
        connBusy.insert(key)
        respond(conn, request) { [weak self] keepAlive in
            guard let self else { return }
            self.queue.async {
                self.connBusy.remove(key)
                guard self.connections[key] != nil else { return }
                if keepAlive { self.drainBuffer(conn, key: key) } else { conn.cancel() }
            }
        }
    }

    private func respond(_ conn: NWConnection, _ req: HTTPRequestHead, done: @escaping Done) {
        let path = req.path.split(separator: "?").first.map(String.init) ?? req.path
        if let text = playlists[path] {
            let body = Data(text.utf8)
            let type = path.hasSuffix(".vtt") ? "text/vtt; charset=utf-8" : "application/vnd.apple.mpegurl"
            let head = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\n"
                + "Content-Length: \(body.count)\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
            var payload = Data(head.utf8)
            if req.method != "HEAD" { payload.append(body) }
            conn.send(content: payload, completion: .contentProcessed { _ in done(true) })
        } else if let make = dynamic[path] {
            let head = req.method == "HEAD"
            Task {
                let body = Data(await make().utf8)
                let header = "HTTP/1.1 200 OK\r\nContent-Type: text/vtt; charset=utf-8\r\n"
                    + "Content-Length: \(body.count)\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
                var payload = Data(header.utf8)
                if !head { payload.append(body) }
                conn.send(content: payload, completion: .contentProcessed { _ in done(true) })
            }
        } else if let urls = tracks[path] {
            let tap = req.headers["range"] != nil ? taps[path] : nil
            // 播放缓存（MediaCache）：按“流文件路径 + 字节范围”查本地；命中就不走网络。只对带 Range 的 GET 生效。
            if MediaCache.enabled, req.method == "GET", let range = req.headers["range"], let first = urls.first {
                let cacheKey = MediaCache.key(path: first.path, range: range)
                let key = ObjectIdentifier(conn)
                MediaCache.shared.readAsync(cacheKey) { [weak self] hit in
                    guard let self else { return }
                    self.queue.async {
                        guard self.connections[key] != nil else { return }
                        if let hit {
                            let head = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\n"
                                + "Connection: keep-alive\r\nContent-Range: \(hit.contentRange)\r\nContent-Length: \(hit.body.count)\r\n\r\n"
                            if let tap { tap(Data(hit.body)) }
                            // 分两次发送：避免把最多 48 MB 的分段复制一份只为拼上几十字节响应头。
                            conn.send(content: Data(head.utf8), completion: .idempotent)
                            conn.send(content: hit.body, completion: .contentProcessed { _ in done(true) })
                            return
                        }
                        self.proxy(conn, req, urls: urls, attempt: 0, tap: tap, cacheKey: cacheKey, done: done)
                    }
                }
                return
            }
            proxy(conn, req, urls: urls, attempt: 0, tap: tap, cacheKey: nil, done: done)
        } else if let url = forwardURL(req.path) {
            if path.hasSuffix(".m3u8") {
                forwardPlaylist(conn, url: url, done: done)
            } else {
                // 直播分片沿用上游的 Content-Type（.ts 不是 video/mp4）。类型错了 AVPlayer 会把这一段扔掉再重拉。
                proxy(conn, req, urls: [url], attempt: 0, passthroughContentType: true, done: done)
            }
        } else {
            sendStatus(conn, "404 Not Found", done: done)
        }
    }

    private func sendStatus(_ conn: NWConnection, _ status: String, done: @escaping Done) {
        let head = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in done(true) })
    }

    // MARK: - 通用转发（直播）

    private func forwardURL(_ rawPath: String) -> URL? {
        guard let origin, var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return nil }
        let parts = rawPath.split(separator: "?", maxSplits: 1).map(String.init)
        var path = parts[0]
        if path.hasPrefix("/__h/") {
            let rest = path.dropFirst("/__h/".count)
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            components.host = String(rest[..<slash])
            path = String(rest[slash...])
        }
        components.percentEncodedPath = path
        components.percentEncodedQuery = parts.count > 1 ? parts[1] : nil
        // 只代理 B 站官方媒体域名：m3u8 里出现的 PCDN、广告或统计地址一律不转发。
        guard let url = components.url, CDNPolicy.isAllowedMediaHost(url) else { return nil }
        return url
    }

    /// 取整个 m3u8，把其中的绝对地址 `https://host/...` 改写为 `/__h/host/...`，相对地址保持不变。
    private func forwardPlaylist(_ conn: NWConnection, url: URL, done: @escaping Done) {
        var request = URLRequest(url: url)
        for (k, v) in upstreamHeaders { request.setValue(v, forHTTPHeaderField: k) }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let connKey = ObjectIdentifier(conn)
        Task {
            let result = await NetClient.fetch(request, on: NetClient.media)
            self.queue.async {
                guard self.connections[connKey] != nil else { return }
                // 直播 CDN 常把 m3u8 302 到另一个节点；跳转后的节点是 PCDN 就放弃这条线路。
                guard let (data, response) = result, response.statusCode == 200,
                    let finalURL = response.url, CDNPolicy.isAllowedMediaHost(finalURL)
                else {
                    self.sendStatus(conn, "502 Bad Gateway", done: done)
                    return
                }
                let text = Self.rewritePlaylist(String(decoding: data, as: UTF8.self), base: finalURL)
                let body = Data(text.utf8)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\n"
                    + "Content-Length: \(body.count)\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
                conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in done(true) })
            }
        }
    }

    /// 把 m3u8 里的地址都改成本机的 `/__h/<host>/path?query`：相对地址按跳转后的地址解析，
    /// 这样分片请求会发到真正提供这份播放列表的节点（而不是跳转前的节点）。
    static func rewritePlaylist(_ text: String, base: URL) -> String {
        func local(_ ref: String) -> String {
            guard let url = URL(string: ref, relativeTo: base)?.absoluteURL, let host = url.host else { return ref }
            var out = "/__h/\(host)\(url.path(percentEncoded: true))"
            if let q = url.query(percentEncoded: true), !q.isEmpty { out += "?" + q }
            return out
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return String(raw) }
            if line.hasPrefix("#") {
                // 标签里的 URI="..."（EXT-X-MAP、EXT-X-KEY、EXT-X-MEDIA 等）。
                guard let r = line.range(of: #"URI="([^"]+)""#, options: .regularExpression) else { return String(raw) }
                let value = String(line[r].dropFirst(5).dropLast())
                return line.replacingCharacters(in: r, with: "URI=\"\(local(value))\"")
            }
            return local(line)
        }.joined(separator: "\n")
    }

    // MARK: - 转发

    private func proxy(
        _ conn: NWConnection, _ req: HTTPRequestHead, urls: [URL], attempt: Int,
        tap: (@Sendable (Data) -> Void)? = nil, cacheKey: String? = nil,
        passthroughContentType: Bool = false, done: @escaping Done
    ) {
        guard attempt < urls.count else {
            sendStatus(conn, "502 Bad Gateway", done: done)
            return
        }
        var upstreamRequest = URLRequest(url: urls[attempt])
        for (k, v) in upstreamHeaders { upstreamRequest.setValue(v, forHTTPHeaderField: k) }
        if let range = req.headers["range"] { upstreamRequest.setValue(range, forHTTPHeaderField: "Range") }

        // 只在 queue 上读写：响应头、数据与完成回调都投递到 queue，保证先判断状态码、再转发数据。
        let connKey = ObjectIdentifier(conn)
        let state = ProxyState()
        state.taskID = upstream.start(
            upstreamRequest,
            onResponse: { [weak self] response in
                guard let self else { return }
                self.queue.async {
                    guard self.connections[connKey] != nil else {
                        self.upstream.cancel(state.taskID)
                        return
                    }
                    guard response.statusCode == 200 || response.statusCode == 206 else {
                        // 发出数据之前失败：取消这次请求，换下一个地址。
                        if self.activeTasks[connKey] == state.taskID { self.activeTasks.removeValue(forKey: connKey) }
                        self.upstream.cancel(state.taskID)
                        self.proxy(
                            conn, req, urls: urls, attempt: attempt + 1, tap: tap, cacheKey: cacheKey,
                            passthroughContentType: passthroughContentType, done: done)
                        return
                    }
                    state.sentHead = true
                    // 只有 206 且带 Content-Range 的响应能缓存（之后要原样回放这两个头）。
                    if response.statusCode == 206 { state.contentRange = response.value(forHTTPHeaderField: "Content-Range") }
                    let mime = passthroughContentType
                        ? (response.mimeType.flatMap { $0.isEmpty ? nil : $0 } ?? Self.mediaType(for: urls[attempt]))
                        : "video/mp4"
                    var head = response.statusCode == 206 ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
                    head += "Content-Type: \(mime)\r\nAccept-Ranges: bytes\r\nConnection: keep-alive\r\n"
                    if let range = response.value(forHTTPHeaderField: "Content-Range") {
                        head += "Content-Range: \(range)\r\n"
                    }
                    if response.expectedContentLength >= 0 {
                        head += "Content-Length: \(response.expectedContentLength)\r\n"
                        let expected = Int(response.expectedContentLength)
                        if expected > 0, expected <= MediaCache.maxEntryBytes,
                            tap != nil || (cacheKey != nil && state.contentRange != nil)
                        {
                            state.captured.reserveCapacity(expected)
                        }
                    } else {
                        // 没有长度却保持连接：AVPlayer 不知道这一段结束了，会一直等到超时，直播就卡死。
                        state.chunked = true
                        head += "Transfer-Encoding: chunked\r\n"
                    }
                    head += "\r\n"
                    conn.send(content: Data(head.utf8), completion: .contentProcessed { error in
                        if error != nil { conn.cancel() }
                    })
                }
            },
            onData: { [weak self] data in
                guard let self else { return }
                self.queue.async {
                    guard self.connections[connKey] != nil else { return }
                    if state.sentHead {
                        let payload = state.chunked ? Self.httpChunk(data) : data
                        guard !payload.isEmpty else { return }
                        conn.send(content: payload, completion: .contentProcessed { error in
                            if error != nil { conn.cancel() }
                        })
                        if tap != nil || (cacheKey != nil && state.contentRange != nil && !state.overflow) {
                            state.captured.append(data)
                            // 太大的不缓存（没有旁路读取时把已收的也丢掉，省内存）。
                            if state.captured.count > MediaCache.maxEntryBytes {
                                state.overflow = true
                                if tap == nil { state.captured = Data() }
                            }
                        }
                    }
                }
            },
            onComplete: { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    if self.activeTasks[connKey] == state.taskID { self.activeTasks.removeValue(forKey: connKey) }
                    guard self.connections[connKey] != nil else { return }
                    if !state.sentHead {
                        // 连接级错误（超时、DNS 等）：换下一个地址。被取消的请求已经交给下一次尝试，这里不再处理。
                        if let error = error as? URLError, error.code == .cancelled { return }
                        self.proxy(
                            conn, req, urls: urls, attempt: attempt + 1, tap: tap, cacheKey: cacheKey,
                            passthroughContentType: passthroughContentType, done: done)
                        return
                    }
                    if error == nil, let tap, !state.captured.isEmpty { tap(state.captured) }
                    if error == nil, let cacheKey, let range = state.contentRange, !state.overflow {
                        MediaCache.shared.write(cacheKey, contentRange: range, body: state.captured)
                    }
                    // 发送按顺序排队，这里之前的数据都已排在前面。
                    // 数据发了一半上游断开：只能断开连接，AVPlayer 会重新请求这一段。
                    if error == nil, state.chunked {
                        conn.send(content: Data("0\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                    }
                    done(error == nil)
                }
            })
        activeTasks[connKey] = state.taskID
    }

    /// 直播分片的扩展名。上游没给 Content-Type 时用它，避免一律标成 video/mp4。
    static func mediaType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "ts": "video/mp2t"
        case "m4s", "mp4", "m4v", "cmfv", "cmfa": "video/mp4"
        case "aac", "m4a": "audio/mp4"
        default: "application/octet-stream"
        }
    }

    /// 一个 HTTP chunk。空数据不编码：`0\r\n` 是结束标记，只能在收完后单独发。
    static func httpChunk(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        var out = Data(String(data.count, radix: 16).utf8)
        out.append(contentsOf: [0x0D, 0x0A])
        out.append(data)
        out.append(contentsOf: [0x0D, 0x0A])
        return out
    }
}

/// 一次转发的状态，只在 `LoopbackServer.queue` 上读写。
private final class ProxyState: @unchecked Sendable {
    var sentHead = false
    var taskID = 0
    var captured = Data()
    var contentRange: String?
    var overflow = false
    /// 上游没有 Content-Length。用分块编码，好让播放器知道这一段结束了。
    var chunked = false
}

/// HTTP 请求的第一行与请求头。
struct HTTPRequestHead {
    let method: String
    let path: String
    let headers: [String: String]

    init?(_ text: String) {
        let lines = text.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return nil }
        method = String(first[0])
        path = String(first[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        self.headers = headers
    }
}

/// 上游 CDN 请求，以流的方式把响应交给回调（URLSessionDataDelegate）。
///
/// 回调在 URLSession 的委托队列上调用；调用方负责投递到自己的队列。`lock` 保护 handlers。
final class UpstreamSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Handler {
        let onResponse: (HTTPURLResponse) -> Void
        let onData: (Data) -> Void
        let onComplete: (Error?) -> Void
    }

    private let lock = NSLock()
    private var handlers: [Int: Handler] = [:]
    private var tasks: [Int: URLSessionDataTask] = [:]
    private var session: URLSession?
    private let protocolClasses: [AnyClass]?

    init(protocolClasses: [AnyClass]? = nil) {
        self.protocolClasses = protocolClasses
        super.init()
    }

    private func getSession() -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let session { return session }
        let config = NetClient.configuration(.media)
        if let protocolClasses { config.protocolClasses = protocolClasses }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        let created = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        session = created
        return created
    }

    func start(
        _ request: URLRequest,
        onResponse: @escaping (HTTPURLResponse) -> Void,
        onData: @escaping (Data) -> Void,
        onComplete: @escaping (Error?) -> Void
    ) -> Int {
        let task = getSession().dataTask(with: request)
        lock.lock()
        handlers[task.taskIdentifier] = Handler(onResponse: onResponse, onData: onData, onComplete: onComplete)
        tasks[task.taskIdentifier] = task
        lock.unlock()
        task.resume()
        return task.taskIdentifier
    }

    func cancel(_ id: Int) {
        lock.lock()
        let task = tasks[id]
        handlers[id] = nil
        tasks[id] = nil
        lock.unlock()
        task?.cancel()
    }

    func cancelAll() {
        lock.lock()
        let all = Array(tasks.values)
        handlers.removeAll()
        tasks.removeAll()
        lock.unlock()
        all.forEach { $0.cancel() }
    }

    /// 结束并销毁底层 URLSession，打破 `URLSession` 对 delegate（`self`）的强引用，避免每次播完泄漏整个会话。
    func invalidate() {
        lock.lock()
        let all = Array(tasks.values)
        let activeSession = session
        session = nil
        handlers.removeAll()
        tasks.removeAll()
        lock.unlock()
        all.forEach { $0.cancel() }
        activeSession?.invalidateAndCancel()
    }

    private func handler(_ id: Int) -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[id]
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse { handler(dataTask.taskIdentifier)?.onResponse(http) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(dataTask.taskIdentifier)?.onData(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let h = handler(task.taskIdentifier)
        lock.lock()
        handlers[task.taskIdentifier] = nil
        tasks[task.taskIdentifier] = nil
        lock.unlock()
        h?.onComplete(error)
    }
}
