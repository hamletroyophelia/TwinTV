import AppKit
import Foundation
import Synchronization
import Testing
@testable import TwinTV

/// 假的图片服务器：延迟 0.4 秒才回一张 8×8 PNG，记录开始与被取消（stopLoading 先于完成）的请求数。
private final class SlowImageProtocol: URLProtocol {
    // URLProtocol is not Sendable in macOS 27. Only this delayed callback crosses a queue.
    private struct Callback: @unchecked Sendable { let target: SlowImageProtocol }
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
        let callback = Callback(target: self)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
            callback.target.complete()
        }
    }
    private func complete() {
        guard !done.exchange(true, ordering: .sequentiallyConsistent) else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.png)
        client?.urlProtocolDidFinishLoading(self)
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

    @Test func clearingImagesAlsoCancelsPrefetchAndSpriteDownloads() async throws {
        reset()
        let pipe = ImagePipeline(protocolClasses: [SlowImageProtocol.self])
        let cover = URL(string: "https://img.test/clear.png")!
        let sprite = URL(string: "https://img.test/sprite.png")!
        #expect(await pipe.spriteImage(for: sprite) != nil)
        #expect(pipe.cachedSprite(sprite) != nil)
        await pipe.prefetch([cover], pixelWidth: 64)
        let pending = Task { await pipe.image(for: cover, pixelWidth: 64) }
        let another = Task { await pipe.spriteImage(for: cover) }
        try await Task.sleep(for: .milliseconds(100))
        await pipe.clear()
        #expect(await pending.value == nil)
        #expect(await another.value == nil)
        #expect(await pipe.inflightCount() == 0)
        #expect(pipe.cached(cover, pixelWidth: 64) == nil)
        #expect(pipe.cachedSprite(sprite) == nil && pipe.cachedSprite(cover) == nil)
        #expect(await pipe.image(for: cover, pixelWidth: 64) != nil)
    }

    @Test func imageOriginsAndNonNetworkSchemes() async throws {
        let pipe = ImagePipeline(protocolClasses: [SlowImageProtocol.self])
        #expect(ImagePipeline.isBiliImage(URL(string: "https://i0.hdslb.com/1.png")!))
        for host in ["i.ytimg.com", "yt3.ggpht.com", "nothdslb.com", "bilibili.com.invalid"] {
            let url = URL(string: "https://\(host)/cover.png")!
            #expect(!ImagePipeline.isBiliImage(url))
            #expect(ImagePipeline.makeRequest(for: url).value(forHTTPHeaderField: "Referer") == nil)
        }
        #expect(await pipe.data(for: URL(fileURLWithPath: "/invalid")) == nil)
        #expect(await pipe.image(for: URL(string: "https://user@img.test/1")!, pixelWidth: 64) == nil)
    }

    /// 大图按目标像素宽度降采样解码，避免把整张 2K/4K 位图常驻内存。
    @Test func decodeDownsamplesLargeImageToMaxPixel() throws {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 800, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try #require(rep.representation(using: .png, properties: [:]))
        let decoded = try #require(ImagePipeline.decode(data, maxPixel: 300))
        // `ImagePipeline.decode` 以真实像素尺寸作为 `NSImage.size`（避免 Retina 2× 下 `NSCGImageSnapshotRep.pixelsWide` 虚报）。
        #expect(max(decoded.size.width, decoded.size.height) <= 300)
        #expect(decoded.size.width == 300)
        #expect(decoded.size.height == 200)
    }

    /// 后台预加载受并发上限限流，避免快速滚动时占满连接池挤占可见封面。
    @Test func prefetchRespectsConcurrencyLimit() async throws {
        reset()
        let pipeline = ImagePipeline(protocolClasses: [SlowImageProtocol.self])
        let urls = (0..<16).map { URL(string: "https://img.test/prefetch\($0).png")! }
        await pipeline.prefetch(urls, pixelWidth: 100)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await pipeline.inflightCount() <= ImagePipeline.maxConcurrentPrefetches)
        #expect(await pipeline.inflightCount() > 0)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await pipeline.inflightCount() == 0)
    }
}
