import AppKit
import Foundation

/// 进度条上的附加信息：分段（章节）、弹幕热力图、高频播放曲线（B 站 PBP / YouTube Most Replayed）、拖动预览缩略图、空降助手片段。
struct SeekBarExtras: Sendable, Equatable {
    var chapters: [PlayerPage.Chapter] = []
    /// 弹幕热力图（0…1 归一化，本地由全量弹幕实时计算或由服务端下发）。
    var density: [Double] = []
    var densityStep: Double = 0
    /// 高频播放曲线（0…1 归一化：B 站官方 PBP 高能曲线 / YouTube Most Replayed 曲线）。
    var replayCurve: [Double] = []
    var replayStep: Double = 0
    var shots: VideoShot?
    /// 进度条上要标色的片段（秒）与颜色（十六进制 RGB）。
    var segments: [Segment] = []

    struct Segment: Sendable, Equatable {
        var from: Double
        var to: Double
        var color: UInt32
        var title: String
    }

    func chapter(at seconds: Double) -> PlayerPage.Chapter? {
        chapters.first { seconds >= $0.from && seconds < $0.to }
    }

    /// 某时间点对应的热力强度（0…1）及其标签（“高频播放”或“弹幕高能”）。
    func heatIntensity(at seconds: Double, duration: Double) -> (score: Double, label: String)? {
        guard duration > 0 else { return nil }
        let frac = min(max(seconds / duration, 0), 1)
        var bestScore = 0.0
        var bestLabel = ""
        if !replayCurve.isEmpty {
            let idx = min(replayCurve.count - 1, max(0, Int((frac * Double(replayCurve.count - 1)).rounded())))
            if replayCurve[idx] > bestScore {
                bestScore = replayCurve[idx]
                bestLabel = "高频播放"
            }
        }
        if !density.isEmpty {
            let idx = min(density.count - 1, max(0, Int((frac * Double(density.count - 1)).rounded())))
            if density[idx] > bestScore {
                bestScore = density[idx]
                bestLabel = "弹幕高能"
            }
        }
        return bestScore > 0 ? (bestScore, bestLabel) : nil
    }

    /// 由本地全量弹幕实时计算平滑弹幕热力图（分桶 + 3 点高斯滤波 + 归一化到 0…1）。
    static func buildDanmakuHeatmap(
        from items: [DanmakuItem],
        duration: Double,
        buckets: Int = 100
    ) -> (values: [Double], step: Double)? {
        guard !items.isEmpty, duration > 1, buckets >= 10 else { return nil }
        let count = min(buckets, max(12, Int(duration.rounded())))
        var raw = Array(repeating: 0.0, count: count)
        let step = duration / Double(count)
        for item in items where item.time >= 0 && item.time <= duration {
            let idx = min(count - 1, max(0, Int(item.time / step)))
            raw[idx] += 1.0
        }
        // 3 点高斯平滑 [0.25, 0.5, 0.25]，消除单桶尖刺，曲线更接近官网丝滑观感。
        var smoothed = raw
        if count >= 3 {
            for i in 1..<(count - 1) {
                smoothed[i] = raw[i - 1] * 0.25 + raw[i] * 0.5 + raw[i + 1] * 0.25
            }
        }
        let peak = smoothed.max() ?? 0
        guard peak > 0 else { return nil }
        return (smoothed.map { $0 / peak }, step)
    }
}

/// `/x/player/videoshot` 的预览雪碧图：每张大图 cols×rows 格，index 是每格对应的秒数。
struct VideoShot: Sendable, Equatable {
    var images: [URL]
    var times: [Double]
    var cols: Int
    var rows: Int
    var width: Int
    var height: Int
    /// `index` 为空时，时间表在这个地址（大端 uint16 秒）。拉下来之后填进 `times`。
    var pvdataURL: URL? = nil

    /// `pvdata` 的 bin：大端 uint16，第 0 项恒为 0，从第 1 项起是每一格的秒数。
    static func times(fromPVData data: Data) -> [Double] {
        guard data.count >= 4, data.count.isMultiple(of: 2) else { return [] }
        var values: [Double] = []
        values.reserveCapacity(data.count / 2)
        var i = 0
        while i + 1 < data.count {
            let value = UInt16(data[i]) << 8 | UInt16(data[i + 1])
            values.append(Double(value))
            i += 2
        }
        guard values.count > 1 else { return [] }
        if values[0] == 0 { values.removeFirst() }
        return values
    }

    /// 某个时间点对应的大图与格子位置。
    /// 优先按 B 站返回的 `times` 精确二分查找；当接口未返回 `index` 时按 `duration` 均匀映射，确保预览始终有画面。
    func frame(at seconds: Double, duration: Double = 0) -> (image: URL, col: Int, row: Int)? {
        let safeCols = max(1, cols)
        let safeRows = max(1, rows)
        guard !images.isEmpty else { return nil }
        let perImage = safeCols * safeRows
        let i: Int
        if !times.isEmpty {
            var lo = 0, hi = times.count - 1, found = 0
            while lo <= hi {
                let mid = (lo + hi) / 2
                if times[mid] <= seconds { found = mid; lo = mid + 1 } else { hi = mid - 1 }
            }
            i = found
        } else if duration > 0 {
            let total = images.count * perImage
            let frac = min(max(seconds / duration, 0), 0.9999)
            i = min(total - 1, max(0, Int(frac * Double(total))))
        } else {
            return nil
        }
        let page = i / perImage
        guard page < images.count else { return nil }
        let cell = i % perImage
        return (images[page], cell % safeCols, cell / safeCols)
    }
}

extension BiliAPI {
    /// B 站 BV 号离线转 AV 号（标准 base58 + XOR 算法），供 PBP 等需要 `aid` 的接口使用。
    static func bv2av(_ bvid: String) -> UInt64? {
        let chars = Array(bvid)
        guard chars.count == 12, chars[0] == "B", chars[1] == "V", chars[2] == "1" else { return nil }
        let alphabet = Array("FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf")
        var sw = chars
        sw.swapAt(3, 9)
        sw.swapAt(4, 7)
        var tmp: UInt64 = 0
        for ch in sw[3...] {
            guard let idx = alphabet.firstIndex(of: ch) else { return nil }
            tmp = tmp * 58 + UInt64(idx)
        }
        return (tmp & 2_251_799_813_685_247) ^ 23_442_827_791_579
    }

    /// 高能进度条：`bvc.bilivideo.com/pbp/data`（官方高频播放 / 弹幕密度曲线，需带 `aid` 与 `r=loader`）。
    static func getDanmakuDensity(cid: UInt64, bvid: String, aid: UInt64 = 0) async -> (values: [Double], step: Double)? {
        let resolvedAid = aid > 0 ? aid : (bv2av(bvid) ?? 0)
        var components = URLComponents(string: "https://bvc.bilivideo.com/pbp/data")!
        var items = [URLQueryItem(name: "cid", value: String(cid))]
        if resolvedAid > 0 { items.append(.init(name: "aid", value: String(resolvedAid))) }
        if !bvid.isEmpty { items.append(.init(name: "bvid", value: bvid)) }
        if resolvedAid > 0 { items.append(.init(name: "r", value: "loader")) }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://www.bilibili.com/video/\(bvid)", forHTTPHeaderField: "Referer")
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent")
        guard let (data, _) = await NetClient.fetch(req) else { return nil }
        return parseDanmakuDensity(data)
    }

    /// 解析 PBP 响应：兼容新版 `modules[].params.data` 包裹格式与旧版顶层 `{step_sec, events.default}` 格式。
    static func parseDanmakuDensity(_ data: Data) -> (values: [Double], step: Double)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let payload: [String: Any]
        if let modules = root["modules"] as? [[String: Any]],
            let pbp = modules.first(where: { ($0["name"] as? String) == "pbp" }) ?? modules.first,
            let params = pbp["params"] as? [String: Any],
            let nested = params["data"] as? [String: Any]
        {
            payload = nested
        } else {
            payload = root
        }
        guard let step = (payload["step_sec"] as? NSNumber)?.doubleValue, step > 0,
            let events = payload["events"] as? [String: Any],
            let raw = events["default"] as? [NSNumber], raw.count > 2
        else { return nil }
        let values = raw.map(\.doubleValue)
        let maxValue = max(values.max() ?? 1, 0.0001)
        return (values.map { $0 / maxValue }, step)
    }

    /// 拖动预览缩略图：`/x/player/videoshot`（index=1 时附带每格时间；无 index 时仍保留雪碧图按时长均匀映射）。
    static func getVideoShot(bvid: String, cid: UInt64) async -> VideoShot? {
        var components = URLComponents(string: apiBase + "/x/player/videoshot")!
        components.queryItems = [.init(name: "bvid", value: bvid), .init(name: "cid", value: String(cid)), .init(name: "index", value: "1")]
        guard let url = components.url else { return nil }
        // 优先用标准浏览器请求头请求 Web 接口，失败时回退到 BiliHTTP（带登录 Cookie）。
        var req = URLRequest(url: url)
        req.setValue("https://www.bilibili.com/video/\(bvid)", forHTTPHeaderField: "Referer")
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent")
        if let (data, _) = await NetClient.fetch(req), let shot = parseVideoShot(data) {
            return await resolvingTimes(shot)
        }
        if let data = try? await BiliHTTP.shared.get(url.absoluteString), let shot = parseVideoShot(data) {
            return await resolvingTimes(shot)
        }
        return nil
    }

    static func parseVideoShot(_ data: Data) -> VideoShot? {
        struct Payload: Decodable {
            var image: [String]?
            var index: [Double]?
            var pvdata: String?
            var img_x_len: Int?
            var img_y_len: Int?
            var img_x_size: Int?
            var img_y_size: Int?
        }
        struct Response: Decodable { var code: Int; var data: Payload? }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.code == 0,
              let p = response.data, let images = p.image, !images.isEmpty
        else { return nil }
        let urls = images.compactMap { absoluteURL($0) }
        guard !urls.isEmpty else { return nil }
        // JSON index 优先。没有时再看 pvdata：内联字节直接解，URL 留给 getVideoShot 去拉。
        var times: [Double] = []
        var pvdataURL: URL?
        if let idx = p.index, idx.count > 1 {
            times = Array(idx.dropFirst())
        } else if let raw = p.pvdata?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if let url = absoluteURL(raw), url.scheme == "http" || url.scheme == "https" {
                pvdataURL = url
            } else if let bytes = Data(base64Encoded: raw, options: .ignoreUnknownCharacters) {
                times = VideoShot.times(fromPVData: bytes)
            }
        }
        let cols = max(1, p.img_x_len ?? 10)
        let rows = max(1, p.img_y_len ?? 10)
        let width = max(1, p.img_x_size ?? 160)
        let height = max(1, p.img_y_size ?? 90)
        return VideoShot(images: urls, times: times, cols: cols, rows: rows, width: width, height: height, pvdataURL: pvdataURL)
    }

    private static func absoluteURL(_ raw: String) -> URL? {
        let text = raw.hasPrefix("//") ? "https:" + raw : raw
        return URL(string: text)
    }

    /// `index` 为空时补拉 `pvdata` 时间表。
    private static func resolvingTimes(_ shot: VideoShot) async -> VideoShot {
        guard shot.times.isEmpty, let url = shot.pvdataURL else { return shot }
        var copy = shot
        let req = ImagePipeline.makeRequest(for: url)
        if let data = await NetClient.fetch(req)?.0 {
            copy.times = VideoShot.times(fromPVData: data)
        }
        return copy
    }
}

/// 预览雪碧图：按需下载，切出单格。
///
/// 下载、解码与缓存都交给 `ImagePipeline`：在后台线程解码、和封面共用一个有上限的内存缓存（按像素计成本，
/// 用得少的先释放）与磁盘缓存。
@MainActor
final class VideoShotCache {
    static let shared = VideoShotCache()
    private var waiters: [URL: [() -> Void]] = [:]
    /// 这一轮播放里已经确认拉不下来的雪碧图，避免悬停时每个刷新都再请求一次。
    private var failed: Set<URL> = []

    /// 拿到雪碧图信息后立即在后台预热前 2 张雪碧图进内存缓存，悬停进度条时秒出预览不等待。
    func prefetch(_ shot: VideoShot) {
        let urls = Array(shot.images.prefix(2))
        guard !urls.isEmpty else { return }
        for url in urls { failed.remove(url) }
        Task { await ImagePipeline.shared.prefetchSprites(urls) }
    }

    /// 直接返回裁切好的 `CGImage`，避免 `NSImage` 包装与 SwiftUI 渲染时的表示层歧义。
    func thumbnailCGImage(_ shot: VideoShot, at seconds: Double, duration: Double = 0, onLoad: @escaping () -> Void) -> CGImage? {
        guard let f = shot.frame(at: seconds, duration: duration) else { return nil }
        if let sheet = ImagePipeline.shared.cachedSprite(f.image) {
            prefetchNeighbor(of: f.image, in: shot)
            return Self.crop(sheet, cellWidth: shot.width, cellHeight: shot.height, cols: shot.cols, rows: shot.rows, col: f.col, row: f.row)
        }
        guard !failed.contains(f.image) else { return nil }
        let firstWaiter = waiters[f.image] == nil
        waiters[f.image, default: []].append(onLoad)
        if firstWaiter {
            let url = f.image
            Task {
                let image = await ImagePipeline.shared.spriteImage(for: url)
                let callbacks = self.waiters.removeValue(forKey: url) ?? []
                if image == nil {
                    self.failed.insert(url)
                } else {
                    for cb in callbacks { cb() }
                }
            }
        }
        return nil
    }

    func thumbnail(_ shot: VideoShot, at seconds: Double, duration: Double = 0, onLoad: @escaping () -> Void) -> NSImage? {
        guard let cell = thumbnailCGImage(shot, at: seconds, duration: duration, onLoad: onLoad) else { return nil }
        return NSImage(cgImage: cell, size: NSSize(width: cell.width, height: cell.height))
    }

    private func prefetchNeighbor(of url: URL, in shot: VideoShot) {
        guard let idx = shot.images.firstIndex(of: url), idx + 1 < shot.images.count else { return }
        let nextURL = shot.images[idx + 1]
        guard ImagePipeline.shared.cachedSprite(nextURL) == nil, !failed.contains(nextURL) else { return }
        Task { await ImagePipeline.shared.prefetchSprites([nextURL]) }
    }

    /// 按接口给的格子宽高，从左上角裁出一格。整图若被等比放大，用宽度反推缩放，末页行数不足时夹紧。
    nonisolated static func crop(_ sheet: CGImage, cellWidth: Int, cellHeight: Int, cols: Int, rows: Int, col: Int, row: Int) -> CGImage? {
        let cols = max(1, cols)
        let cellW = max(1, cellWidth)
        let cellH = max(1, cellHeight)
        let scale = Double(sheet.width) / Double(cols * cellW)
        guard scale > 0 else { return nil }
        let cw = max(1, Int((Double(cellW) * scale).rounded()))
        let ch = max(1, Int((Double(cellH) * scale).rounded()))
        guard cw > 0, ch > 0, cw <= sheet.width, ch <= sheet.height else { return nil }
        let maxCol = max(0, (sheet.width / cw) - 1)
        let maxRow = max(0, (sheet.height / ch) - 1)
        let c = min(max(0, col), maxCol)
        let r = min(max(0, row), min(maxRow, max(0, rows - 1)))
        let x = c * cw
        let y = r * ch
        let rect = CGRect(x: x, y: y, width: min(cw, sheet.width - x), height: min(ch, sheet.height - y))
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return sheet.cropping(to: rect)
    }

    nonisolated static func thumbnail(_ sheet: CGImage, shot: VideoShot, col: Int, row: Int) -> NSImage? {
        guard let cell = crop(sheet, cellWidth: shot.width, cellHeight: shot.height, cols: shot.cols, rows: shot.rows, col: col, row: row)
        else { return nil }
        return NSImage(cgImage: cell, size: NSSize(width: cell.width, height: cell.height))
    }
}
