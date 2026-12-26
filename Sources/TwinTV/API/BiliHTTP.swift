import Foundation

/// B 站接口的错误，对应 wiliwili `ErrorCallback(message, code)` 的两个参数。
struct BiliError: LocalizedError, Sendable {
    let message: String
    let code: Int

    var errorDescription: String? { message }
}

/// B 站 HTTP 客户端，移植自 wiliwili `bilibili::HTTP`（`api/bilibili/util/http.hpp`）。
///
/// 与上游一致：固定的 User-Agent、Referer、Origin 请求头；Cookie 手动拼进请求头（上游注释：cpr 的 Cookie
/// 算法不符合 RFC 6265，所以手动设置）；响应外层是 `{code, message, data|result}`，`code != 0` 时报错。
/// 不同的是网络栈换成 URLSession（HTTP/2、HTTP/3 与系统连接复用），不再需要 curl 的 DNS 共享与线程锁。
final class BiliHTTP: Sendable {
    static let shared = BiliHTTP()

    private let session: URLSession
    private let retryPolicy: NetClient.RetryPolicy
    let cookies = CookieStore()
    let wbi = WBIKeyStore()
    let cache: ResponseCache
    private let buvid = BuvidStore()

    static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func browserHeaders(
        referer: String = "https://www.bilibili.com/",
        origin: String = "https://www.bilibili.com"
    ) -> [String: String] {
        [
            "User-Agent": browserUserAgent,
            "Referer": referer,
            "Origin": origin,
        ]
    }

    init(
        session: URLSession? = nil,
        retryPolicy: NetClient.RetryPolicy = .default,
        cache: ResponseCache = ResponseCache(maxEntries: 256)
    ) {
        if let session {
            self.session = session
        } else {
            // Cookie 手动拼进请求头，所以用 api 配置（不带系统 Cookie 罐、不缓存）。
            let config = NetClient.configuration(.api)
            // 上游 HTTP::TIMEOUT 默认 10 秒。
            config.timeoutIntervalForRequest = 10
            config.httpAdditionalHeaders = [
                "User-Agent": "wiliwili",
                "Referer": "https://www.bilibili.com/client",
                "Origin": "https://www.bilibili.com",
            ]
            self.session = URLSession(configuration: config, delegate: NetClient.SameOrigin(), delegateQueue: nil)
        }
        self.retryPolicy = retryPolicy
        self.cache = cache
    }

    static func trusts(_ url: URL) -> Bool {
        guard url.scheme == "https", (url.port ?? 443) == 443, let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return false }
        return host == "bilibili.com" || host.hasSuffix(".bilibili.com")
    }

    /// 按 URL 前缀失效只读元数据响应缓存。
    func invalidateCache(prefix: String) async {
        await cache.invalidate(prefix: prefix)
    }

    /// 清空全部只读元数据响应缓存（例如切换账号/登出时调用）。
    func clearCache() async {
        await cache.clear()
    }

    /// 一个 GET 从查缓存、等待签名到写入结果都绑定同一次登录。只在完整解码成功后缓存。
    private func read<T: Sendable>(
        _ url: String, _ parameters: [(String, String)], headers: [String: String]?,
        cacheTTL: TimeInterval?, signed: Bool,
        decode: (Data) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let state = await cookies.snapshot()
        let ttl = cacheTTL ?? 0
        let key = ttl > 0 ? ResponseCache.cacheKey(url: url, parameters: parameters, scope: state.scope) : nil
        if let key, let cached = await cache.get(key), let decoded = try? decode(cached) {
            try await cookies.check(state.generation)
            return decoded
        }
        var query = parameters
        if signed {
            let mixin = try await wbi.mixinKey(using: self)
            query = WBI.sign(parameters, mixinKey: mixin)
        }
        let data = try await getRaw(url, query, headers: headers, generation: state.generation).0
        let decoded = try decode(data)
        if let key { await cache.set(key, data: data, ttl: ttl) }
        try await cookies.check(state.generation)
        return decoded
    }

    func getResult<T: Decodable & Sendable>(
        _ url: String, _ parameters: [(String, String)] = [], as type: T.Type = T.self,
        headers: [String: String]? = nil, cacheTTL: TimeInterval? = nil
    ) async throws -> T {
        try await read(url, parameters, headers: headers, cacheTTL: cacheTTL, signed: false) {
            try Self.parseEnvelope($0, as: type)
        }
    }

    /// 缓存按签名前参数建键，避免时间戳变化导致缓存失效。
    func getWithWbi(
        _ url: String, _ parameters: [(String, String)] = [],
        headers: [String: String]? = nil, cacheTTL: TimeInterval? = nil
    ) async throws -> Data {
        try await read(url, parameters, headers: headers, cacheTTL: cacheTTL, signed: true) {
            if (cacheTTL ?? 0) > 0 { try Self.validateEnvelope($0) }
            return $0
        }
    }

    func getResultWithWbi<T: Decodable & Sendable>(
        _ url: String, _ parameters: [(String, String)] = [], as type: T.Type = T.self,
        headers: [String: String]? = nil, cacheTTL: TimeInterval? = nil
    ) async throws -> T {
        try await read(url, parameters, headers: headers, cacheTTL: cacheTTL, signed: true) {
            try Self.parseEnvelope($0, as: type)
        }
    }

    /// 确保 Cookie 中已有服务端签发的 `buvid3`/`buvid4`（空间动态等接口会校验风控指纹）。
    /// 失败不抛错，允许后续请求继续使用既有 Cookie。
    func ensureBuvid() async {
        await buvid.ensure(using: self)
    }

    /// 发送 GET 请求，返回原始响应体；非 200 状态码按上游文案报错。
    func get(
        _ url: String,
        _ parameters: [(String, String)] = [],
        headers: [String: String]? = nil,
        cacheTTL: TimeInterval? = nil
    ) async throws -> Data {
        try await read(url, parameters, headers: headers, cacheTTL: cacheTTL, signed: false) {
            if (cacheTTL ?? 0) > 0 { try Self.validateEnvelope($0) }
            return $0
        }
    }

    /// 表单 POST，对应上游 `postResultAsync`：只检查外层 code，不关心 data。
    /// `referer` 用来覆盖会话默认来源（直播发弹幕要带直播间地址）。
    func postForm(_ url: String, _ form: [(String, String)], referer: String? = nil) async throws {
        let data = try await postFormData(url, form, referer: referer)
        struct Head: Decodable { let code: Int; let message: String?; let msg: String? }
        guard let head = try? JSONDecoder().decode(Head.self, from: data) else {
            throw BiliError(message: "服务器返回的数据格式已变化，请稍后重试。", code: 200)
        }
        if head.code != 0 {
            let text = [head.message, head.msg].compactMap { $0 }.first { !$0.isEmpty } ?? "\(head.code)"
            throw BiliError(message: text, code: head.code)
        }
    }

    /// 表单 POST 并解析 data（发评论后要拿到新评论）。
    func postFormResult<T: Decodable & Sendable>(_ url: String, _ form: [(String, String)]) async throws -> T {
        try Self.parseEnvelope(try await postFormData(url, form), as: T.self)
    }

    private func postFormData(_ url: String, _ form: [(String, String)], referer: String? = nil) async throws -> Data {
        guard let requestURL = URL(string: url),
              Self.trusts(requestURL) || !form.contains(where: { $0.0.hasPrefix("csrf") })
        else { throw BiliError(message: "请求地址无效。", code: -1) }
        try Task.checkCancellation()
        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
            if let page = URL(string: referer), let scheme = page.scheme, let host = page.host {
                request.setValue("\(scheme)://\(host)", forHTTPHeaderField: "Origin")
            }
        }
        request.httpBody = Data(WBI.encodeQuery(form).utf8)
        let sessionState = await cookies.snapshot()
        guard !form.contains(where: { $0.0.hasPrefix("csrf") && $0.1 != sessionState.csrf }) else {
            throw CancellationError()
        }
        if Self.trusts(requestURL), !sessionState.header.isEmpty {
            request.setValue(sessionState.header, forHTTPHeaderField: "Cookie")
        }
        let (data, http): (Data, HTTPURLResponse)
        do {
            // POST 写入操作绝不自动重试。
            (data, http) = try await NetClient.response(request, on: session, retry: .none)
        } catch {
            if error.isCancellation || error is URLError { throw error }
            throw BiliError(message: error.localizedDescription, code: -1)
        }
        try await cookies.check(sessionState.generation)
        if http.statusCode != 200 {
            throw BiliError(message: "Network error. [Status code: \(http.statusCode) ]", code: http.statusCode)
        }
        return data
    }

    /// 与 `get` 相同，另外返回响应头（登录轮询要从 Set-Cookie 里取 Cookie）。
    /// `cookieOverride` 不为空时只发送这些 Cookie（对应上游轮询登录时临时替换 HTTP::COOKIES）。
    func getRaw(
        _ url: String,
        _ parameters: [(String, String)] = [],
        cookieOverride: [String: String]? = nil,
        headers: [String: String]? = nil,
        generation: Int? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard var components = URLComponents(string: url) else {
            throw BiliError(message: "请求地址无效。", code: -1)
        }
        if !parameters.isEmpty {
            // 用与签名相同的编码，保证服务端校验 w_rid 时看到的是同一串参数。
            components.percentEncodedQuery = WBI.encodeQuery(parameters)
        }
        guard let requestURL = components.url else {
            throw BiliError(message: "请求地址无效。", code: -1)
        }
        var request = URLRequest(url: requestURL)
        if let headers {
            for (field, value) in headers where !["cookie", "authorization"].contains(field.lowercased()) {
                request.setValue(value, forHTTPHeaderField: field)
            }
        }
        let sessionState = await cookies.snapshot()
        try Task.checkCancellation()
        if let generation, generation != sessionState.generation { throw CancellationError() }
        let cookieHeader = if let cookieOverride {
            cookieOverride.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        } else {
            sessionState.header
        }
        if Self.trusts(requestURL), !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let (data, http): (Data, HTTPURLResponse)
        do {
            (data, http) = try await NetClient.response(request, on: session, retry: retryPolicy)
        } catch {
            if error.isCancellation || error is URLError { throw error }
            throw BiliError(message: error.localizedDescription, code: -1)
        }
        try await cookies.check(sessionState.generation)
        if http.statusCode != 200 {
            throw BiliError(
                message: "Network error. [Status code: \(http.statusCode) ]", code: http.statusCode)
        }
        return (data, http)
    }

    /// 校验 `{code, message}` 外层（供自行解析 `data` 的接口使用，避免静默吞掉 `-352`/`-101`/`-412` 等错误）。
    static func validateEnvelope(_ data: Data) throws {
        struct Head: Decodable {
            let code: Int
            let message: String?
            let msg: String?
        }
        guard let head = try? JSONDecoder().decode(Head.self, from: data) else {
            throw BiliError(message: "服务器返回的数据格式已变化，请稍后重试。", code: 200)
        }
        guard head.code == 0 else {
            let text = [head.message, head.msg].compactMap { $0 }.first { !$0.isEmpty } ?? "\(head.code)"
            throw BiliError(message: text, code: head.code)
        }
    }

    /// 解析 `{code, message, data|result}` 外层，对应上游 `HTTP::parseJson`。
    static func parseEnvelope<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        let envelope: Envelope<T>
        do {
            envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
        } catch {
            throw BiliError(message: "服务器返回的数据格式已变化，请稍后重试。", code: 200)
        }
        guard envelope.code == 0 else {
            throw BiliError(message: envelope.message ?? "请求参数有误。", code: envelope.code)
        }
        if let value = envelope.data ?? envelope.result {
            return value
        }
        throw BiliError(message: "服务器没有返回可用数据。", code: -1)
    }

    private struct Envelope<T: Decodable>: Decodable {
        let code: Int
        let message: String?
        let data: T?
        let result: T?

        enum CodingKeys: String, CodingKey { case code, message, data, result }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            code = try c.decode(Int.self, forKey: .code)
            message = try? c.decodeIfPresent(String.self, forKey: .message)
            // data 可能是 null 或与期望类型不同的空值；只有 code == 0 时才关心它能否解出。
            if code == 0 {
                data = try c.decodeIfPresent(T.self, forKey: .data)
                result = data == nil ? try c.decodeIfPresent(T.self, forKey: .result) : nil
            } else {
                data = nil
                result = nil
            }
        }
    }
}

/// 请求用的 Cookie，移植自 wiliwili `ProgramConfig` 的 cookie 部分。
///
/// 上游在启动时生成一个不以 `infoc` 结尾的 32 位十六进制 `buvid3`（获取直播分区等接口需要，否则报 352）。
/// 登录后的 Cookie 由账号模块写入，并持久化到钥匙串（登录功能接入时实现）。
actor CookieStore {
    private var values: [String: String] = [:]

    init() {
        values["buvid3"] = Self.randomHex(32)
    }

    private(set) var generation = 0
    var scope: String { "\(userID.isEmpty ? "anon" : userID)-\(generation)" }
    func snapshot() -> (generation: Int, scope: String, header: String, csrf: String) {
        (generation, scope, headerValue(), csrf)
    }

    func check(_ expected: Int) throws {
        try Task.checkCancellation()
        guard expected == generation else { throw CancellationError() }
    }

    nonisolated static func isLogin(_ values: [String: String]) -> Bool {
        guard let uid = values["DedeUserID"], let number = UInt64(uid), number > 0 else { return false }
        return !(values["bili_jct"] ?? "").isEmpty && !(values["SESSDATA"] ?? "").isEmpty
    }

    /// Replace the whole set so optional cookies from an earlier login cannot survive a switch.
    func replace(with newValues: [String: String]) {
        values = newValues
        if values["buvid3"] == nil { values["buvid3"] = Self.randomHex(32) }
        generation += 1
    }

    /// 登出时清空登录 Cookie，只保留新的 buvid3。
    func resetToAnonymous() {
        replace(with: [:])
    }

    func all() -> [String: String] { values }

    func set(_ newValues: [String: String], generation expected: Int) {
        guard expected == generation else { return }
        values.merge(newValues) { _, new in new }
    }

    func value(_ key: String) -> String? { values[key] }

    /// 对应上游 `ProgramConfig::getCSRF()`。
    var csrf: String { values["bili_jct"] ?? "" }
    /// 对应上游 `ProgramConfig::getUserID()`。
    var userID: String { values["DedeUserID"] ?? "" }
    /// 对应上游 `ProgramConfig::hasLoginInfo()`。
    var hasLoginInfo: Bool { Self.isLogin(values) }

    func headerValue() -> String {
        values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    static func randomHex(_ length: Int) -> String {
        let digits = Array("0123456789ABCDEF")
        return String((0..<length).map { _ in digits[Int.random(in: 0..<16)] })
    }
}

/// 懒加载 `/x/frontend/finger/spi` 签发的 `buvid3` / `buvid4`，供空间动态等风控较严的 Web 接口使用。
private actor BuvidStore {
    private var fetched = false
    private var inFlight: Task<Void, Never>?

    func ensure(using http: BiliHTTP) async {
        if fetched, await http.cookies.value("buvid4") != nil { return }
        if let inFlight {
            await inFlight.value
            return
        }
        let task = Task {
            let generation = await http.cookies.generation
            struct SPI: Decodable {
                let b_3: String?
                let b_4: String?
            }
            if let spi: SPI = try? await http.getResult(
                BiliAPI.apiBase + "/x/frontend/finger/spi",
                headers: BiliHTTP.browserHeaders()
            ) {
                var update: [String: String] = [:]
                if let b3 = spi.b_3, !b3.isEmpty { update["buvid3"] = b3 }
                if let b4 = spi.b_4, !b4.isEmpty { update["buvid4"] = b4 }
                if !update.isEmpty { await http.cookies.set(update, generation: generation) }
            }
        }
        inFlight = task
        await task.value
        inFlight = nil
        fetched = true
    }
}
