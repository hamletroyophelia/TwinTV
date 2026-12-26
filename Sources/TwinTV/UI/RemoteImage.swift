import AppKit
import ImageIO
import SwiftUI

/// 图片管线：网络 → 磁盘缓存（URLCache）→ 按显示尺寸降采样解码（后台线程）→ 内存缓存（NSCache）。
///
/// 取代 SwiftUI 的 AsyncImage：AsyncImage 没有内存缓存，网格滚动时卡片反复出现就反复下载、整张解码，
/// 是滚动掉帧和内存上涨的主要来源。这里同一张图只下载一次、只解码成需要的像素尺寸。
actor ImagePipeline {
    static let shared = ImagePipeline()

    private let session: URLSession
    private let ephemeral: URLSession
    private var discardedThrough = 0
    /// NSCache 本身线程安全；标成 nonisolated 让界面能同步查缓存（见 `cached`）。
    private nonisolated(unsafe) let memory = NSCache<NSString, NSImage>()
    /// 进度条雪碧图：原尺寸 CGImage，不和封面共用降采样缓存（降采样会对不齐格子，反取位图也会得到 nil）。
    private nonisolated(unsafe) let sprites = NSCache<NSString, SpriteSheet>()
    /// 进行中的下载与等它的人数。等的人都取消了（卡片滑出屏幕），下载也取消，不占着连接让屏幕上的封面排队。
    private struct Flight {
        let id: Int
        let task: Task<NSImage?, Never>
        var waiters: Int
    }
    private var inflight: [String: Flight] = [:]
    private var activePrefetches = 0
    /// 后台预加载并发上限：避免快速滚动时占满 URLSession 连接池，挤占当前屏幕可见封面的加载。
    nonisolated static let maxConcurrentPrefetches = 6
    private struct SpriteFlight {
        let id: Int
        let task: Task<CGImage?, Never>
    }
    private var spriteInflight: [String: SpriteFlight] = [:]
    private var nextFlightID = 0

    private let urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 100 << 20)

    /// 磁盘缓存占用（字节）。
    func diskUsage() -> Int { urlCache.currentDiskUsage }

    /// 清除磁盘与内存里的图片缓存。
    func clear() {
        discardedThrough = nextFlightID
        for flight in inflight.values { flight.task.cancel() }
        for flight in spriteInflight.values { flight.task.cancel() }
        inflight.removeAll()
        spriteInflight.removeAll()
        activePrefetches = 0
        memory.removeAllObjects()
        sprites.removeAllObjects()
        urlCache.removeAllCachedResponses()
    }

    init(protocolClasses: [AnyClass]? = nil) {
        // 封面与头像的磁盘缓存：100 MB 足够存下几千张缩略图，重启后滚动历史内容不再重新下载。
        let config = NetClient.configuration(.images, cache: urlCache)
        if let protocolClasses { config.protocolClasses = protocolClasses }  // 测试用假网络
        session = URLSession(configuration: config)
        // YouTube thumbnails and channel avatars are only cached in memory.
        let transient = NetClient.configuration(.images)
        transient.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let protocolClasses { transient.protocolClasses = protocolClasses }
        ephemeral = URLSession(configuration: transient)
        // 内存缓存上限约 150 MB（按解码后的像素计），并限制条目数防止小图标无限堆积。
        memory.totalCostLimit = 150 << 20
        memory.countLimit = 300
        // 一张高清雪碧图大约 50 MB，留出两三张给进度条预览，不挤占封面缓存。
        sprites.totalCostLimit = 180 << 20
        sprites.countLimit = 6
    }

    /// 同步查内存缓存：滚回已经看过的卡片时直接显示，不经过一次异步往返（否则每张都会先空白再淡入）。
    nonisolated func cached(_ url: URL, pixelWidth: Int) -> NSImage? {
        memory.object(forKey: "\(url.absoluteString)#\(pixelWidth)" as NSString)
    }

    private nonisolated static func accepts(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") &&
            url.host != nil && url.user == nil && url.password == nil
    }

    nonisolated static func isBiliImage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), accepts(url) else { return false }
        return ["hdslb.com", "bilivideo.com", "bilibili.com"].contains {
            host == $0 || host.hasSuffix("." + $0)
        }
    }

    private func imageSession(_ url: URL) -> URLSession {
        Self.isBiliImage(url) ? session : ephemeral
    }

    /// 构造带浏览器 UA 与（针对 B 站 CDN 的）Referer 请求，防止 `hdslb.com/bfs/videoshot/` 等雪碧图返回 403。
    nonisolated static func makeRequest(for url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent")
        if isBiliImage(url) {
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        }
        return req
    }

    /// `pixelWidth`：按屏幕像素计的目标宽度；解码结果不超过它。
    func image(for url: URL, pixelWidth: Int) async -> NSImage? {
        guard Self.accepts(url), !Task.isCancelled else { return nil }
        let key = "\(url.absoluteString)#\(pixelWidth)" as NSString
        if let cached = memory.object(forKey: key) { return cached }
        let flight: Flight
        if var existing = inflight[key as String] {
            existing.waiters += 1
            flight = existing
        } else {
            let session = imageSession(url)
            let request = Self.makeRequest(for: url)
            let task = Task<NSImage?, Never>.detached(priority: .utility) {
                guard let (data, resp) = try? await session.data(for: request), !Task.isCancelled else { return nil }
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
                return Self.decode(data, maxPixel: pixelWidth)
            }
            nextFlightID += 1
            flight = Flight(id: nextFlightID, task: task, waiters: 1)
        }
        inflight[key as String] = flight
        let name = key as String, id = flight.id, task = flight.task
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(name, id: id) }
        }
        guard id > discardedThrough else { return nil }
        if inflight[key as String]?.id == flight.id { inflight[key as String] = nil }
        if let image {
            memory.setObject(image, forKey: key, cost: Self.pixelCost(of: image))
        }
        return image
    }

    /// 一个等待者走了；没人等了就取消下载。
    private func leave(_ key: String, id: Int) {
        guard var flight = inflight[key], flight.id == id else { return }
        flight.waiters -= 1
        if flight.waiters > 0 {
            inflight[key] = flight
        } else {
            flight.task.cancel()
            inflight[key] = nil
        }
    }

    /// 进行中的下载数（测试用）。
    func inflightCount() -> Int { inflight.count }

    /// 预加载即将滚入视口的封面图（后台低优先级解码进内存缓存，滚到时同步命中零闪烁）。
    /// 受 `maxConcurrentPrefetches` 限流，避免快速滚动时抢占屏幕内可见封面的网络带宽。
    func prefetch(_ urls: [URL], pixelWidth: Int) {
        for url in urls.prefix(16) where Self.accepts(url) {
            let session = imageSession(url)
            guard activePrefetches < Self.maxConcurrentPrefetches else { break }
            let keyStr = "\(url.absoluteString)#\(pixelWidth)"
            if memory.object(forKey: keyStr as NSString) != nil || inflight[keyStr] != nil { continue }
            let request = Self.makeRequest(for: url)
            let task = Task<NSImage?, Never>.detached(priority: .background) {
                guard let (data, resp) = try? await session.data(for: request), !Task.isCancelled else { return nil }
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
                return Self.decode(data, maxPixel: pixelWidth)
            }
            nextFlightID += 1
            let id = nextFlightID
            activePrefetches += 1
            inflight[keyStr] = Flight(id: id, task: task, waiters: 1)
            Task {
                let img = await task.value
                self.finishPrefetch(key: keyStr, id: id, image: img)
            }
        }
    }

    private func finishPrefetch(key: String, id: Int, image: NSImage?) {
        guard id > discardedThrough else { return }
        activePrefetches = max(0, activePrefetches - 1)
        if let image {
            memory.setObject(image, forKey: key as NSString, cost: Self.pixelCost(of: image))
        }
        if inflight[key]?.id == id { inflight[key] = nil }
    }

    /// 原始字节（复制、保存原图用）。走同一个会话，磁盘缓存里有就不再下载。
    func data(for url: URL) async -> Data? {
        guard Self.accepts(url), let (data, response) = try? await imageSession(url).data(for: Self.makeRequest(for: url)),
              !Task.isCancelled, let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    /// 同步查一张已解码的大图里的位图（拖动预览要在拖动中同步取格子）。
    /// 雪碧图不要走这里：`NSImage.cgImage(forProposedRect: nil)` 对 `NSImage(cgImage:)` 经常返回 nil。
    nonisolated func cachedCGImage(_ url: URL, pixelWidth: Int) -> CGImage? {
        cached(url, pixelWidth: pixelWidth)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// 同步查一张已原尺寸解码的雪碧图。
    nonisolated func cachedSprite(_ url: URL) -> CGImage? {
        sprites.object(forKey: url.absoluteString as NSString)?.image
    }

    /// 原尺寸/高清下载并解码雪碧图。非 2xx 不写入内存缓存；忽略磁盘缓存，避免以前不带 Referer 的 403 被反复命中。
    func spriteImage(for url: URL) async -> CGImage? {
        guard Self.accepts(url), !Task.isCancelled else { return nil }
        let key = url.absoluteString
        if let hit = sprites.object(forKey: key as NSString) { return hit.image }
        if let existing = spriteInflight[key] {
            let image = await existing.task.value
            guard existing.id > discardedThrough else { return nil }
            if let image, sprites.object(forKey: key as NSString) == nil {
                sprites.setObject(SpriteSheet(image), forKey: key as NSString, cost: image.width * image.height * 4)
            }
            return image
        }
        let session = imageSession(url)
        var request = Self.makeRequest(for: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = Task<CGImage?, Never>.detached(priority: .userInitiated) {
            guard let (data, resp) = try? await session.data(for: request), !Task.isCancelled else { return nil }
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            return Self.decodeSprite(data)
        }
        nextFlightID += 1
        let flight = SpriteFlight(id: nextFlightID, task: task)
        spriteInflight[key] = flight
        let image = await task.value
        guard flight.id > discardedThrough else { return nil }
        if spriteInflight[key]?.id == flight.id { spriteInflight[key] = nil }
        if let image {
            sprites.setObject(SpriteSheet(image), forKey: key as NSString, cost: image.width * image.height * 4)
        }
        return image
    }

    /// 预热进度条前 2 张雪碧图，悬停时直接命中内存缓存且不互相挤出。
    func prefetchSprites(_ urls: [URL]) async {
        let initialDiscard = discardedThrough
        for url in urls.prefix(2) {
            guard !Task.isCancelled, discardedThrough == initialDiscard else { return }
            if sprites.object(forKey: url.absoluteString as NSString) != nil { continue }
            _ = await spriteImage(for: url)
        }
    }

    /// 计算 `decode` 生成的 `NSImage` 真实像素字节开销：`decode` 把 `image.size` 设为 `CGImage` 像素尺寸，
    /// 避免 Retina 屏上 `NSCGImageSnapshotRep.pixelsWide` 按 2× 缩放虚报 4 倍开销导致 `NSCache` 过早驱逐。
    private nonisolated static func pixelCost(of image: NSImage) -> Int {
        let w = max(1, Int(image.size.width.rounded()))
        let h = max(1, Int(image.size.height.rounded()))
        return w * h * 4
    }

    /// ImageIO 降采样：直接解码成目标尺寸，不先解出整张大图，且关闭源图缓存避免保留原图位图。
    nonisolated static func decode(_ data: Data, maxPixel: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        guard let cg else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// 雪碧图解码：保留完整网格比例；对于 B 站 4800×2700 超大高清雪碧图（单张 52 MB）等比限幅到 2400px 宽（13 MB，单格仍达 240×135），
    /// 避免 4 倍内存占用导致 NSCache 立即驱逐首页雪碧图。
    nonisolated static func decodeSprite(_ data: Data) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let maxSide = max(width, height)
        if maxSide > 2400 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return scaled
            }
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// 进度条雪碧图的内存缓存项。CGImage 不可变，跨线程只读。
private final class SpriteSheet: NSObject, @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

/// 使用 `ImagePipeline` 的图片视图。`contentMode` 与 AsyncImage 的 resizable + aspectRatio 用法一致。
struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    /// 显示宽度（点）；用于决定解码尺寸，默认按卡片封面。
    var width: CGFloat = 340
    /// 可选：这次加载结束（成功或失败）时置 true，换地址时置 false。卡片用它决定何时显示占位动画。
    var finished: Binding<Bool>? = nil

    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?
    @State private var loadedURL: URL?

    var body: some View {
        let pixels = Int(width * scale)
        // 同步直读内存缓存：滚回已看过的卡片时首帧即出图，避免先空白一帧再淡入的布局与重绘抖动。
        let displayImage: NSImage? = {
            if loadedURL == url, let image { return image }
            guard let url else { return nil }
            return ImagePipeline.shared.cached(url, pixelWidth: pixels)
        }()
        ZStack {
            if let displayImage {
                Image(nsImage: displayImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                loadedURL = nil
                finished?.wrappedValue = true
                return
            }
            if let hit = ImagePipeline.shared.cached(url, pixelWidth: pixels) {
                image = hit
                loadedURL = url
                finished?.wrappedValue = true
                return
            }
            // 换了地址（卡片复用）时先清掉旧图，避免短暂显示别的视频的封面。
            if image != nil {
                image = nil
                loadedURL = nil
            }
            if finished?.wrappedValue == true { finished?.wrappedValue = false }
            let loaded = await ImagePipeline.shared.image(for: url, pixelWidth: pixels)
            guard !Task.isCancelled else { return }
            withAnimation(TwinMotion.fade) {
                image = loaded
                loadedURL = url
                finished?.wrappedValue = true
            }
        }
    }
}
