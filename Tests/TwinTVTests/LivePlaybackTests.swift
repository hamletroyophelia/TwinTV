import Foundation
import Network
import Synchronization
import Testing
@testable import TwinTV

@Suite struct LiveLatencyPolicyTests {
    @Test func 正常缓冲不跳() {
        #expect(LiveLatencyPolicy.action(latency: 8, waiting: 0, hasPlayed: true) == .none)
        #expect(LiveLatencyPolicy.action(latency: 12, waiting: 2, hasPlayed: true) == .none)
    }

    @Test func 落后超过阈值才追() {
        #expect(LiveLatencyPolicy.action(latency: 24, waiting: 0, hasPlayed: true) == .none)
        #expect(LiveLatencyPolicy.action(latency: 24.1, waiting: 0, hasPlayed: false) == .seek)
    }

    @Test func 贴着直播点卡住时不往前跳() {
        // 缓冲已经顶到直播点，再 seek 只会跳一下然后继续空。
        #expect(LiveLatencyPolicy.action(latency: 2, waiting: 30, hasPlayed: true) == .none)
        #expect(LiveLatencyPolicy.action(latency: LiveLatencyPolicy.offset + 3, waiting: 30, hasPlayed: true) == .none)
    }

    @Test func 已经播起来后又卡住且直播点跑远才跳() {
        let far = LiveLatencyPolicy.offset + 3.1
        #expect(LiveLatencyPolicy.action(latency: far, waiting: 11, hasPlayed: true) == .none)
        #expect(LiveLatencyPolicy.action(latency: far, waiting: 12, hasPlayed: false) == .none)
        #expect(LiveLatencyPolicy.action(latency: far, waiting: 12, hasPlayed: true) == .seek)
    }

    @Test func 无效延迟不动() {
        #expect(LiveLatencyPolicy.action(latency: .nan, waiting: 30, hasPlayed: true) == .none)
        #expect(LiveLatencyPolicy.action(latency: .infinity, waiting: 0, hasPlayed: true) == .none)
    }

    @Test func 分块编码带长度和结束标记() {
        let chunk = LoopbackServer.httpChunk(Data("abcde".utf8))
        #expect(String(decoding: chunk, as: UTF8.self) == "5\r\nabcde\r\n")
        #expect(LoopbackServer.httpChunk(Data()).isEmpty)
        #expect(LoopbackServer.mediaType(for: URL(string: "https://upos.bilivideo.com/a.ts")!) == "video/mp2t")
        #expect(LoopbackServer.mediaType(for: URL(string: "https://upos.bilivideo.com/a.m4s")!) == "video/mp4")
    }
}

@Suite(.serialized) struct LiveProxyTests {
    /// 上游回 200，但不给 Content-Length。转发必须用分块编码把这段收完，并保留 video/mp2t。
    private final class OpenEndedTS: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "video/mp2t"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("abcde".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    @Test func 直播分片没有长度时分块写回并保留类型() async throws {
        let upstream = UpstreamSession(protocolClasses: [OpenEndedTS.self])
        let server = LoopbackServer(
            playlists: [:], tracks: [:], upstreamHeaders: [:],
            origin: URL(string: "https://upos-sz-mirrorcos.bilivideo.com")!,
            upstream: upstream)
        defer { server.stop() }
        let port = try await server.start()
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        conn.start(queue: DispatchQueue(label: "test.live.proxy"))
        let req = "GET /__h/upos-sz-mirrorcos.bilivideo.com/live/a.ts HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(req.utf8), completion: .idempotent)

        let box = MutexBox()
        let reader = ConnectionReader(conn: conn, box: box)
        reader.pull()
        let text = await box.text(until: "0\r\n\r\n", timeout: .seconds(3))
        #expect(text.contains("Content-Type: video/mp2t"))
        #expect(text.contains("Transfer-Encoding: chunked"))
        #expect(text.contains("5\r\nabcde\r\n"))
        #expect(text.contains("0\r\n\r\n"))
        conn.cancel()
    }
}

/// 测试里攒 NWConnection 的字节。
private final class MutexBox: @unchecked Sendable {
    private let state = Mutex<(data: Data, ended: Bool)>((Data(), false))

    func append(_ chunk: Data) {
        state.withLock { $0.data.append(chunk) }
    }

    func finish() {
        state.withLock { $0.ended = true }
    }

    func text(until marker: String, timeout: Duration) async -> String {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            let snapshot = state.withLock { $0 }
            let text = String(decoding: snapshot.data, as: UTF8.self)
            if text.contains(marker) || snapshot.ended { return text }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let snapshot = state.withLock { $0.data }
        return String(decoding: snapshot, as: UTF8.self)
    }
}

private final class ConnectionReader: @unchecked Sendable {
    let conn: NWConnection
    let box: MutexBox
    init(conn: NWConnection, box: MutexBox) {
        self.conn = conn
        self.box = box
    }
    func pull() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, complete, error in
            if let data { box.append(data) }
            if complete || error != nil { box.finish() } else { pull() }
        }
    }
}
