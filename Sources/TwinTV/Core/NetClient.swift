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

    /// 小体积 JSON 与 WebSocket 共用的会话。
    static let api = URLSession(configuration: configuration(.api))
    /// CDN 范围读取共用的会话。
    static let media = URLSession(configuration: configuration(.media))

    /// 发请求，返回响应体与 HTTP 响应；网络错误照常抛出，不检查状态码（调用方要拿状态码报错时用它）。
    static func response(_ request: URLRequest, on session: URLSession = api) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    /// 发请求，只在 2xx 时返回结果；网络错误、取消与非 2xx 都返回 nil（“取不到就算了”的调用方用它）。
    static func fetch(_ request: URLRequest, on session: URLSession = api) async -> (Data, HTTPURLResponse)? {
        guard let (data, http) = try? await response(request, on: session), (200..<300).contains(http.statusCode)
        else { return nil }
        return (data, http)
    }

    /// GET 一个地址，只要 2xx 的响应体。
    static func data(_ url: URL, on session: URLSession = api) async -> Data? {
        await fetch(URLRequest(url: url), on: session)?.0
    }
}
