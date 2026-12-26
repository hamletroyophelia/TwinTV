import Foundation

/// Resolve a shared b23.tv code only on an explicit open. Never follow the redirect as a browser.
/// The destination is converted to an app route without retaining tracking parameters.
enum BiliShortLink {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func canonical(_ url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.lowercased() == "b23.tv",
              url.user == nil, url.password == nil, url.port == nil,
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              path.hasPrefix("/"), !path.hasPrefix("//") else { return nil }
        let code = path.dropFirst().dropLast(path.hasSuffix("/") ? 1 : 0)
        guard (3...32).contains(code.utf8.count),
              code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return URL(string: "https://b23.tv/" + code)
    }

    static func destination(_ location: String) -> LinkRouter.Match? {
        guard location.utf8.count <= 8192, let url = URL(string: location),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil,
              ["www.bilibili.com", "m.bilibili.com", "bilibili.com", "live.bilibili.com"].contains(url.host?.lowercased() ?? ""),
              let match = LinkRouter.parse(url) else { return nil }
        switch match.target {
        case .video, .season, .live: return match
        default: return nil
        }
    }

    static func resolve(_ url: URL) async throws -> LinkRouter.Match {
        guard let target = canonical(url) else { throw URLError(.badURL) }
        var request = URLRequest(url: target, timeoutInterval: 8)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await NetClient.api.bytes(for: request, delegate: NoRedirect())
        defer { bytes.task.cancel() }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, [301, 302, 303, 307, 308].contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let result = destination(location) else { throw URLError(.unsupportedURL) }
        return result
    }
}
