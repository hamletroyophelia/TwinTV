import AppKit
import Foundation
import Synchronization
import Testing
@testable import TwinTV

/// 假的图片服务器：延迟 0.4 秒才回一张 8×8 PNG，记录开始与被取消（stopLoading 先于完成）的请求数。
private final class SlowImageProtocol: URLProtocol, @unchecked Sendable {
    static let started = Atomic<Int>(0)
    static let cancelled = Atomic<Int>(0)
    private let done = Atomic<Bool>(false)

    static let png: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.started.add(1, ordering: .sequentiallyConsistent)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { [self] in
            guard !done.exchange(true, ordering: .sequentiallyConsistent) else { return }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.png)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {
        if !done.exchange(true, ordering: .sequentiallyConsistent) {
            Self.cancelled.add(1, ordering: .sequentiallyConsistent)
        }
    }
}

@Suite(.serialized) struct ImagePipelineTests {
    private func reset() {
        SlowImageProtocol.started.store(0, ordering: .sequentiallyConsistent)
        SlowImageProtocol.cancelled.store(0, ordering: .sequentiallyConsistent)
    }

    /// 卡片滑出屏幕（等待的任务取消）：下载被取消，不再占连接。
    @Test func cancelledWaiterCancelsDownload() async throws {
        reset()
        let pipeline = ImagePipeline(protocolClasses: [SlowImageProtocol.self])
        let urls = (0..<20).map { URL(string: "https://img.test/cover\($0).png")! }
        let tasks = urls.map { url in Task { await pipeline.image(for: url, pixelWidth: 100) } }
        try await Task.sleep(for: .milliseconds(100))
        tasks.forEach { $0.cancel() }
        for t in tasks { #expect(await t.value == nil) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await pipeline.inflightCount() == 0)
        #expect(SlowImageProtocol.cancelled.load(ordering: .sequentiallyConsistent) == SlowImageProtocol.started.load(ordering: .sequentiallyConsistent))
        #expect(SlowImageProtocol.started.load(ordering: .sequentiallyConsistent) > 0)
    }

    /// 两张卡片等同一张图：一张走了，另一张照样拿到图，只下载一次。
    @Test func sharedDownloadSurvivesOneCancel() async throws {
        reset()
        let pipeline = ImagePipeline(protocolClasses: [SlowImageProtocol.self])
        let url = URL(string: "https://img.test/shared.png")!
        let leaving = Task { await pipeline.image(for: url, pixelWidth: 100) }
        let staying = Task { await pipeline.image(for: url, pixelWidth: 100) }
        try await Task.sleep(for: .milliseconds(100))
        leaving.cancel()
        let image = await staying.value
        #expect(image != nil)
        #expect(SlowImageProtocol.started.load(ordering: .sequentiallyConsistent) == 1)
        #expect(SlowImageProtocol.cancelled.load(ordering: .sequentiallyConsistent) == 0)
        #expect(pipeline.cached(url, pixelWidth: 100) != nil)
        #expect(await pipeline.inflightCount() == 0)
    }

    /// 没人取消：正常下载、解码、进内存缓存。
    @Test func normalLoadCaches() async {
        reset()
        let pipeline = ImagePipeline(protocolClasses: [SlowImageProtocol.self])
        let url = URL(string: "https://img.test/normal.png")!
        #expect(await pipeline.image(for: url, pixelWidth: 64) != nil)
        #expect(pipeline.cached(url, pixelWidth: 64) != nil)
    }
}
