import Foundation

/// 统一的网络客户端：所有 URLSession 的配置都从这里出，调用方不再各自 `URLSession.shared` 或手写配置。
///
/// 按用途分四种配置（`Profile`），同一用途共用一个会话，连接池与 HTTP/2 复用在同类请求之间共享：
/// - `api`：小体积 JSON（字幕、空降助手、弹幕密度、YouTube 接口、直播弹幕 WebSocket）。不用系统 Cookie 罐
///   （需要 Cookie 的请求自己带请求头），不进 URLCache——这些响应一次性使用，缓存只占内存。
/// - `media`：CDN 媒体的小范围读取（SIDX、初始化段、m3u8）。不缓存、15 秒超时、每个主机 8 条连接。
/// - `download`：离线下载的大文件流，不缓存，超时沿用系统默认（慢 CDN 上 15 秒空闲太短）。
/// - `images`：封面与头像，带调用方给的磁盘缓存，先读缓存。
///
/// 需要委托回调（流式代理、断点续传）或自带缓存的会话，用 `configuration(_:)` 取配置再自己建会话。
enum NetClient {
    enum Profile: Sendable {
        case api, media, download, images
    }

    static func configuration(_ profile: Profile, cache: URLCache? = nil) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        switch profile {
        case .api:
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
        case .media:
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 15
            config.httpMaximumConnectionsPerHost = 8
        case .download:
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
        case .images:
            config.urlCache = cache
            config.requestCachePolicy = .returnCacheDataElseLoad
            config.httpMaximumConnectionsPerHost = 6
        }
        return config
    }

    /// Credential-bearing requests should never be sent on to a different origin.
    final class SameOrigin: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let source = task.originalRequest?.url, let target = request.url,
                  source.scheme == "https", target.scheme == source.scheme, target.host == source.host,
                  target.port == source.port, target.user == nil, target.password == nil else { return nil }
            return request
        }
    }
    static let authenticated = URLSession(configuration: configuration(.api), delegate: SameOrigin(), delegateQueue: nil)

    /// 小体积 JSON 与 WebSocket 共用的会话。
    static let api = URLSession(configuration: configuration(.api))
    /// CDN 范围读取共用的会话。
    static let media = URLSession(configuration: configuration(.media))

    /// 幂等 GET 请求的有界指数退避重试策略：
    /// 仅对临时网络故障（超时/断连/DNS/离线）与 HTTP 429/502/503/504 生效，遵守并限制 `Retry-After`；
    /// 绝不重试 POST 写入或 401/403/404 等鉴权与业务错误。
    struct RetryPolicy: Sendable, Equatable {
        var maxRetries: Int = 2
        var baseDelay: TimeInterval = 0.4
        var maxDelay: TimeInterval = 5.0
        var maxRetryAfter: TimeInterval = 8.0
        var jitterFraction: Double = 0.25

        static let `default` = RetryPolicy()
        static let none = RetryPolicy(maxRetries: 0)
    }

    static let retryableStatusCodes: Set<Int> = [429, 502, 503, 504]

    static func isIdempotent(_ request: URLRequest) -> Bool {
        (request.httpMethod ?? "GET").uppercased() == "GET"
    }

    static func isRetryableStatus(_ statusCode: Int) -> Bool {
        retryableStatusCodes.contains(statusCode)
    }

    static func isRetryableError(_ error: Error) -> Bool {
        if error.isCancellation { return false }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
            .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    /// 解析 HTTP `Retry-After` 响应头（支持秒数与 RFC 1123 日期格式）。
    static func parseRetryAfter(_ response: HTTPURLResponse, now: Date = Date()) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        if let seconds = Double(raw), seconds.isFinite, seconds >= 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSince(now))
        }
        return nil
    }

    /// 计算第 `attempt`（从 0 开始）次重试前的退避时长（秒）。
    static func retryDelay(
        attempt: Int,
        policy: RetryPolicy,
        response: HTTPURLResponse? = nil,
        random: Double = Double.random(in: 0...1),
        now: Date = Date()
    ) -> TimeInterval {
        if let response, let retryAfter = parseRetryAfter(response, now: now) {
            return min(max(0, retryAfter), policy.maxRetryAfter)
        }
        let exponential = min(policy.maxDelay, policy.baseDelay * pow(2.0, Double(max(0, attempt))))
        let clampedRandom = min(1, max(0, random))
        let jitter = exponential * max(0, policy.jitterFraction) * clampedRandom
        return min(policy.maxDelay, exponential + jitter)
    }

    /// 发请求，返回响应体与 HTTP 响应；网络错误照常抛出，不检查状态码（调用方要拿状态码报错时用它）。
    /// 对幂等 GET 的临时网络故障与 429/502/503/504 自动按 `policy` 有界退避重试；非 GET 永不重试。
    static func response(
        _ request: URLRequest,
        on session: URLSession = api,
        retry policy: RetryPolicy = .default,
        sleep: (@Sendable (TimeInterval) async throws -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let canRetry = policy.maxRetries > 0 && isIdempotent(request)
        let maxAttempts = canRetry ? (1 + policy.maxRetries) : 1
        let sleeper: @Sendable (TimeInterval) async throws -> Void = sleep ?? { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }

        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if canRetry, attempt + 1 < maxAttempts, isRetryableStatus(http.statusCode) {
                    let delay = retryDelay(attempt: attempt, policy: policy, response: http)
                    try await sleeper(delay)
                    continue
                }
                return (data, http)
            } catch {
                if canRetry, attempt + 1 < maxAttempts, isRetryableError(error) {
                    let delay = retryDelay(attempt: attempt, policy: policy)
                    try await sleeper(delay)
                    continue
                }
                throw error
            }
        }
        throw URLError(.unknown)
    }

    /// 发请求，只在 2xx 时返回结果；网络错误、取消与非 2xx 都返回 nil（“取不到就算了”的调用方用它）。
    static func fetch(
        _ request: URLRequest,
        on session: URLSession = api,
        retry policy: RetryPolicy = .default
    ) async -> (Data, HTTPURLResponse)? {
        guard let (data, http) = try? await response(request, on: session, retry: policy),
            (200..<300).contains(http.statusCode)
        else { return nil }
        return (data, http)
    }

    /// GET 一个地址，只要 2xx 的响应体。
    static func data(
        _ url: URL,
        on session: URLSession = api,
        retry policy: RetryPolicy = .default
    ) async -> Data? {
        await fetch(URLRequest(url: url), on: session, retry: policy)?.0
    }
}
