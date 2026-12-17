import Foundation
import Testing
@testable import TwinTV

/// 假的网络层：按路径返回固定状态码，不发真实请求。
private final class StubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        if url.path == "/fail" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let status = Int(url.lastPathComponent) ?? 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("body-\(status)".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct NetClientTests {
    private let session: URLSession = {
        let config = NetClient.configuration(.api)
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }()

    private func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://stub.test\(path)")!) }

    @Test func fetchReturnsOnly2xx() async {
        #expect(await NetClient.fetch(request("/200"), on: session)?.0 == Data("body-200".utf8))
        #expect(await NetClient.fetch(request("/206"), on: session)?.1.statusCode == 206)
        #expect(await NetClient.fetch(request("/404"), on: session) == nil)
        #expect(await NetClient.fetch(request("/502"), on: session) == nil)
        #expect(await NetClient.fetch(request("/fail"), on: session) == nil)
    }

    @Test func dataReturnsBody() async {
        #expect(await NetClient.data(URL(string: "https://stub.test/200")!, on: session) == Data("body-200".utf8))
        #expect(await NetClient.data(URL(string: "https://stub.test/500")!, on: session) == nil)
    }

    @Test func responseKeepsStatusAndThrowsOnTransportError() async throws {
        let (_, http) = try await NetClient.response(request("/403"), on: session)
        #expect(http.statusCode == 403)
        await #expect(throws: (any Error).self) { try await NetClient.response(request("/fail"), on: session) }
    }

    @Test func profilesConfigureCachingAndCookies() {
        for profile in [NetClient.Profile.api, .media, .download] {
            let c = NetClient.configuration(profile)
            #expect(c.urlCache == nil)
            #expect(c.requestCachePolicy == .reloadIgnoringLocalCacheData)
            #expect(c.httpCookieStorage == nil)
            #expect(c.httpShouldSetCookies == false)
        }
        #expect(NetClient.configuration(.media).timeoutIntervalForRequest == 15)
        #expect(NetClient.configuration(.media).httpMaximumConnectionsPerHost == 8)
        #expect(NetClient.configuration(.download).timeoutIntervalForRequest == 60)
        let cache = URLCache(memoryCapacity: 0, diskCapacity: 0)
        let images = NetClient.configuration(.images, cache: cache)
        #expect(images.urlCache === cache)
        #expect(images.requestCachePolicy == .returnCacheDataElseLoad)
        // 每次取到的是新配置：调用方改自己的那份不影响别人。
        NetClient.configuration(.api).timeoutIntervalForRequest = 1
        #expect(NetClient.configuration(.api).timeoutIntervalForRequest == 60)
    }

    /// 守住“统一客户端”：除 NetClient 外，源码里不再出现 `URLSession.shared` 或手写的会话配置。
    @Test func noSessionsOutsideNetClient() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/TwinTV")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "NetClient.swift" }
        #expect(files.count > 20)
        var offenders: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                if code.contains("URLSession.shared") || code.contains("URLSessionConfiguration.") {
                    offenders.append("\(file.lastPathComponent):\(i + 1)")
                }
            }
        }
        #expect(offenders.isEmpty, "Use NetClient instead: \(offenders)")
    }
}
