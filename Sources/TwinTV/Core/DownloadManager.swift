import AVFoundation
import AppKit
import Foundation
import Observation

// 下载（离线缓存）：哔哩哔哩的普通视频与番剧 / 影视。
// - 取账号本身能看的流（未登录 480P，登录 1080P，大会员更高），不绕过任何限制；
//   带版权保护（DRM）的流、只有试看片段的集不下载；
// - 分离的视频流与音频流各自下载到“未完成”目录，支持断点续传（HTTP Range），中断、退出后从已下的字节继续；
// - 下完后用系统的 AVAssetExportSession 直通封装成一个 MP4（不转码，不需要 ffmpeg）；
// - 下载好的视频在 App 里打开时直接播本地文件（弹幕等仍在线取）。
// YouTube 不提供下载：YouTube 拒绝非官方播放器取流，这个 App 只用官方嵌入播放器播放。

enum DownloadSettings {
    static let folderKey = "download.folder"
    /// 清晰度上限（qn）：0 = 账号能拿到的最高；80 = 1080P，64 = 720P，32 = 480P。
    static let qualityKey = "download.quality"
    static let concurrentKey = "download.concurrent"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [qualityKey: 80, concurrentKey: 2])
    }

    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: folderKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return movies.appendingPathComponent("双台", isDirectory: true)
    }

    static var quality: Int { UserDefaults.standard.integer(forKey: qualityKey) }
    static var concurrent: Int { min(4, max(1, UserDefaults.standard.integer(forKey: concurrentKey))) }
}

struct DownloadItem: Codable, Identifiable, Hashable, Sendable {
    enum State: String, Codable, Sendable {
        case queued, downloading, merging, done, failed, paused
    }

    /// 普通视频 “bvid-cid”；番剧 “ep<集编号>-cid”。
    var id: String
    var bvid: String
    var cid: UInt64
    var title: String
    /// 分 P 名（单 P 视频为空）。
    var part = ""
    var author = ""
    var cover = ""
    var state: State = .queued
    var received: Int64 = 0
    var total: Int64 = 0
    var qualityName = ""
    var filePath = ""
    var error = ""
    var added = Date().timeIntervalSince1970
    /// 番剧 / 影视的集编号与 season 编号（普通视频为 nil）。可选是为了兼容旧的下载记录。
    var epID: UInt64?
    var seasonID: UInt64?

    var isEpisode: Bool { epID != nil }

    var progress: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
    var displayTitle: String { part.isEmpty || part == title ? title : "\(title) · \(part)" }
    var fileURL: URL? { filePath.isEmpty ? nil : URL(fileURLWithPath: filePath) }
}

@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    typealias Executor = @Sendable (
        DownloadItem,
        @escaping @Sendable (Int64, Int64) -> Void,
        @escaping @Sendable (String) -> Void
    ) async throws -> Result

    private(set) var items: [DownloadItem] = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private let partialDirectoryURL: URL
    @ObservationIgnored private let executor: Executor
    @ObservationIgnored private let io = DispatchQueue(label: "com.wiliwili.mac.downloads.io", qos: .utility)

    var activeCount: Int { items.filter { $0.state == .queued || $0.state == .downloading || $0.state == .merging }.count }

    private static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.wiliwili.mac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var defaultStoreURL: URL { supportDirectory.appendingPathComponent("downloads.json") }

    /// 未完成的分片（`<id>-<清晰度>-<编码>-v.part` / `-a.part`）。放在 Application Support 而不是 Caches：
    /// 系统清缓存时不会把下了一半的文件清掉。任务完成或被删除时删掉。
    private nonisolated static var partialDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.wiliwili.mac", isDirectory: true)
            .appendingPathComponent("downloads-partial", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 某个任务留下的全部分片文件。
    private nonisolated static func partials(of id: String, in directory: URL = partialDirectory) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(id + "-") }
    }

    private nonisolated static func removePartials(of id: String, in directory: URL = partialDirectory) {
        for url in partials(of: id, in: directory) { try? FileManager.default.removeItem(at: url) }
    }

    init(
        storeURL: URL? = nil,
        partialDirectory: URL? = nil,
        executor: Executor? = nil
    ) {
        let resolvedStore = storeURL ?? Self.defaultStoreURL
        let resolvedPartial = partialDirectory ?? Self.partialDirectory
        try? FileManager.default.createDirectory(at: resolvedPartial, withIntermediateDirectories: true)
        self.storeURL = resolvedStore
        self.partialDirectoryURL = resolvedPartial
        self.executor = executor ?? { item, onProgress, onStage in
            try await Self.run(item, onProgress: onProgress, onStage: onStage)
        }
        let list = AtomicJSONStore.load([DownloadItem].self, from: resolvedStore, default: []).value
        if !list.isEmpty {
            items = list.map { item in
                var item = item
                // 上次退出时没下完的：标成暂停，已下的部分还在，点继续就接着下。
                if item.state == .queued || item.state == .downloading || item.state == .merging {
                    item.state = .paused
                    item.error = ""
                }
                // 文件被移走或删掉的：标出来。
                if item.state == .done, !FileManager.default.fileExists(atPath: item.filePath) {
                    item.state = .failed
                    item.error = "文件已不在原位置"
                }
                return item
            }
        }
        // 清掉不属于任何未完成任务的分片（任务已删除、已完成，或旧版本留下的）。
        let unfinished = items.filter { $0.state != .done }.map { $0.id + "-" }
        for url in (try? FileManager.default.contentsOfDirectory(at: resolvedPartial, includingPropertiesForKeys: nil)) ?? []
        where !unfinished.contains(where: { url.lastPathComponent.hasPrefix($0) }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func save(force: Bool = true) {
        if !force, Date().timeIntervalSince(lastSave) < 2 { return }
        lastSave = Date()
        let snapshot = items
        let url = storeURL
        io.async {
            try? AtomicJSONStore.save(snapshot, to: url)
        }
    }

    // MARK: - 查询

    func item(bvid: String, cid: UInt64) -> DownloadItem? { items.first { $0.id == "\(bvid)-\(cid)" } }

    /// 按 cid 找（番剧的集没有稳定的 bvid，cid 在全站唯一）。
    func item(cid: UInt64) -> DownloadItem? { items.first { $0.cid == cid } }

    /// 已下载完成且文件还在：播放时直接用它。
    func localFile(cid: UInt64) -> (item: DownloadItem, url: URL)? {
        guard let item = item(cid: cid), item.state == .done, let url = item.fileURL,
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return (item, url)
    }

    // MARK: - 操作

    func enqueue(bvid: String, cid: UInt64, title: String, part: String = "", author: String = "", cover: String = "") {
        let id = "\(bvid)-\(cid)"
        if let existing = items.first(where: { $0.id == id }) {
            if existing.state == .failed || existing.state == .paused { resume(id) }
            return
        }
        items.insert(DownloadItem(id: id, bvid: bvid, cid: cid, title: title, part: part, author: author, cover: cover), at: 0)
        save()
        pump()
    }

    /// 番剧 / 影视的一集。
    func enqueueEpisode(
        seasonID: UInt64, epID: UInt64, cid: UInt64, bvid: String, seasonTitle: String, episodeTitle: String, cover: String
    ) {
        let id = "ep\(epID)-\(cid)"
        if let existing = items.first(where: { $0.id == id }) {
            if existing.state == .failed || existing.state == .paused { resume(id) }
            return
        }
        var item = DownloadItem(id: id, bvid: bvid, cid: cid, title: seasonTitle, part: episodeTitle, cover: cover)
        item.epID = epID
        item.seasonID = seasonID
        items.insert(item, at: 0)
        save()
        pump()
    }

    /// 继续（暂停的、失败的都从已下的位置接着下）。
    func resume(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state == .failed || items[i].state == .paused
        else { return }
        items[i].state = .queued
        items[i].error = ""
        save()
        pump()
    }

    /// 暂停：停下任务，已下的部分保留，之后可以继续。
    func pause(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        if let i = items.firstIndex(where: { $0.id == id }), items[i].state != .done {
            items[i].state = .paused
            items[i].error = ""
        }
        save()
        pump()
    }

    /// 从列表移除；`deleteFile` 时把下载好的文件移到废纸篓（可以从废纸篓恢复）。
    func remove(_ id: String, deleteFile: Bool) {
        tasks[id]?.cancel()
        tasks[id] = nil
        if deleteFile, let url = items.first(where: { $0.id == id })?.fileURL,
            FileManager.default.fileExists(atPath: url.path)
        {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        items.removeAll { $0.id == id }
        Self.removePartials(of: id, in: partialDirectoryURL)
        save()
        pump()
    }

    func reveal(_ id: String) {
        guard let url = items.first(where: { $0.id == id })?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// 已完成的总大小。
    var completedBytes: Int64 { items.filter { $0.state == .done }.reduce(0) { $0 + $1.total } }

    // MARK: - 执行

    /// 有空位就开始排队中的任务。
    private func pump() {
        let running = items.filter { $0.state == .downloading || $0.state == .merging }.count
        var free = DownloadSettings.concurrent - running
        for item in items.reversed() where free > 0 && item.state == .queued && tasks[item.id] == nil {
            free -= 1
            start(item)
        }
    }

    private func update(_ id: String, _ change: (inout DownloadItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    private func start(_ item: DownloadItem) {
        let id = item.id
        update(id) { $0.state = .downloading }
        let exec = executor
        tasks[id] = Task { [weak self] in
            do {
                let result = try await exec(item, { received, total in
                    Task { @MainActor in
                        self?.update(id) {
                            $0.received = received
                            $0.total = total
                        }
                    }
                }, { name in
                    Task { @MainActor in
                        self?.update(id) {
                            $0.qualityName = name
                            if name == "合并中" { $0.state = .merging }
                        }
                    }
                })
                guard let self, !Task.isCancelled else { return }
                self.update(id) {
                    $0.state = .done
                    $0.filePath = result.file.path
                    $0.qualityName = result.quality
                    $0.total = result.bytes
                    $0.received = result.bytes
                }
            } catch {
                guard let self, !Task.isCancelled, !error.isCancellation else { return }
                self.update(id) {
                    $0.state = .failed
                    $0.error = error.twinUserMessage
                }
            }
            guard let self else { return }
            self.tasks[id] = nil
            self.save()
            self.pump()
        }
    }

    struct Result: Sendable {
        var file: URL
        var quality: String
        var bytes: Int64
    }

    struct DownloadError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// 一个任务的全过程：取流地址 → 下载视频流与音频流 → 封装成 MP4。在后台执行。
    private nonisolated static func run(
        _ item: DownloadItem, onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        onStage: @escaping @Sendable (String) -> Void
    ) async throws -> Result {
        // 每次（包括续传）都重新取地址：CDN 地址带有效期，旧地址过期后拿不到数据。
        let referer: String
        let playURL: PlayURL
        if let epID = item.epID {
            referer = "https://www.bilibili.com/bangumi/play/ep\(epID)"
            playURL = try await BiliAPI.getSeasonURL(cid: item.cid)
            // 不绕过版权保护：加密的流不下载；只有试看片段的集（没买 / 不是大会员）也不下载。
            if playURL.isDRM { throw DownloadError(message: "这一集受版权保护（DRM），无法下载") }
            if playURL.isPreview { throw DownloadError(message: "这一集当前账号只能试看，无法下载") }
        } else {
            referer = "https://www.bilibili.com/video/\(item.bvid)"
            playURL = try await BiliAPI.getVideoURL(bvid: item.bvid, cid: item.cid)
        }
        let headers = PlaybackSession.cdnHeaders(referer: referer)
        let folder = DownloadSettings.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = partialDirectory

        // 老视频：只有整段 MP4。
        guard let dash = playURL.dash, !dash.video.isEmpty else {
            guard let first = playURL.durl.first, playURL.durl.count == 1 else {
                throw DownloadError(message: playURL.durl.isEmpty ? "没有可下载的视频流" : "这个视频是分段 FLV，暂不支持下载")
            }
            let urls = CDNPolicy.vodURLs([first.url] + first.backupURL)
            if urls.first?.path.hasSuffix(".flv") == true { throw DownloadError(message: "这个视频只有 FLV 格式，暂不支持下载") }
            let name = playURL.qualityName(playURL.quality)
            onStage(name)
            let whole = temp.appendingPathComponent("\(item.id)-\(playURL.quality)-0-v.part")
            for url in partials(of: item.id) where url != whole { try? FileManager.default.removeItem(at: url) }
            try await fetch(urls, headers: headers, to: whole) { onProgress($0, $1) }
            let dest = destination(for: item, in: folder)
            try FileManager.default.moveItem(at: whole, to: dest)
            return Result(file: dest, quality: name, bytes: fileSize(dest))
        }

        // 选流：不超过设置的清晰度上限；编码优先 HEVC（体积小、全系硬解），其次 AVC、AV1；HDR 档不下载。
        let cap = DownloadSettings.quality
        let sdr = dash.video.filter { !PlaybackSession.hdrQualityIDs.contains($0.id) }
        let ids = Set(sdr.map(\.id))
        let quality = (cap > 0 ? ids.filter { $0 <= cap }.max() : nil) ?? (cap > 0 ? ids.min() : ids.max()) ?? 0
        let candidates = sdr.filter { $0.id == quality }
        let order: [PlaybackSession.Codec] = [.hevc, .avc, .av1]
        guard
            let video = order.lazy.compactMap({ codec in
                candidates.filter { $0.codecid == codec.rawValue && PlaybackSession.hardwareDecodes(codec) }
                    .max { $0.bandwidth < $1.bandwidth }
            }).first ?? candidates.max(by: { $0.bandwidth < $1.bandwidth })
        else { throw DownloadError(message: "没有可下载的视频流") }
        let audio = dash.audio.max { $0.bandwidth < $1.bandwidth }
        let name = playURL.qualityName(quality)
        onStage(name)
        // 分片文件名带清晰度与编码：续传时选到的是同一路流才接着写；设置改了清晰度就丢掉旧分片重新下。
        let stem = "\(item.id)-\(quality)-\(video.codecid)"
        let videoTemp = temp.appendingPathComponent("\(stem)-v.part")
        let audioTemp = temp.appendingPathComponent("\(stem)-a.part")
        for url in partials(of: item.id) where url != videoTemp && url != audioTemp { try? FileManager.default.removeItem(at: url) }

        // 进度：两路流合在一起算。音频大小未知前先只看视频。
        let progress = ProgressBox()
        let report: @Sendable () -> Void = { onProgress(progress.received, progress.total) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await fetch(CDNPolicy.vodURLs(video.allURLs), headers: headers, to: videoTemp) {
                    progress.set(video: $0, total: $1)
                    report()
                }
            }
            if let audio {
                group.addTask {
                    try await fetch(CDNPolicy.vodURLs(audio.allURLs), headers: headers, to: audioTemp) {
                        progress.set(audio: $0, total: $1)
                        report()
                    }
                }
            }
            try await group.waitForAll()
        }
        try Task.checkCancellation()

        onStage("合并中")
        let dest = destination(for: item, in: folder)
        // AVFoundation 按扩展名认格式：封装前把分片改名为 .mp4（同一目录内改名，不复制数据）。
        let videoFile = videoTemp.deletingPathExtension().appendingPathExtension("mp4")
        let audioFile = audioTemp.deletingPathExtension().appendingPathExtension("mp4")
        try? FileManager.default.removeItem(at: videoFile)
        try FileManager.default.moveItem(at: videoTemp, to: videoFile)
        if audio != nil {
            try? FileManager.default.removeItem(at: audioFile)
            try FileManager.default.moveItem(at: audioTemp, to: audioFile)
        }
        do {
            try await mux(video: videoFile, audio: audio == nil ? nil : audioFile, to: dest)
        } catch {
            // 封装失败多半是分片损坏：删掉，下次重试从头下。
            try? FileManager.default.removeItem(at: dest)
            removePartials(of: item.id)
            throw error
        }
        removePartials(of: item.id)
        return Result(file: dest, quality: name, bytes: fileSize(dest))
    }

    private nonisolated static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    /// “标题 - 分P [BV号].mp4”，去掉文件名里不能用的字符；重名时加序号。
    private nonisolated static func destination(for item: DownloadItem, in folder: URL) -> URL {
        var name = item.displayTitle.replacingOccurrences(of: " · ", with: " - ")
        for bad in ["/", ":", "\\", "\n", "\r", "\t"] { name = name.replacingOccurrences(of: bad, with: " ") }
        name = String(name.trimmingCharacters(in: .whitespaces).prefix(80))
        if name.isEmpty { name = item.bvid }
        let base = "\(name) [\(item.bvid)]"
        var url = folder.appendingPathComponent(base + ".mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).mp4")
            n += 1
        }
        return url
    }

    /// 依次尝试各个 CDN 地址，把整个文件下载到 `file`；`file` 已有内容时从那里续传。
    private nonisolated static func fetch(
        _ urls: [URL], headers: [String: String], to file: URL, progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        var lastError: Error = DownloadError(message: "没有可用的下载地址")
        for url in urls {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            request.timeoutInterval = 30
            do {
                try await RangeDownload.run(request, to: file, progress: progress)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError
    }

    /// 视频流 + 音频流直通封装成 MP4（不转码，几秒内完成）。
    private nonisolated static func mux(video: URL, audio: URL?, to dest: URL) async throws {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: video)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
            let target = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw DownloadError(message: "下载的视频流无法读取") }
        let videoDuration = try await videoAsset.load(.duration)
        try target.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
        if let audio {
            let audioAsset = AVURLAsset(url: audio)
            if let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first,
                let audioTarget = composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            {
                let audioDuration = try await audioAsset.load(.duration)
                try audioTarget.insertTimeRange(
                    CMTimeRange(start: .zero, duration: min(audioDuration, videoDuration)), of: audioTrack, at: .zero)
            }
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw DownloadError(message: "无法创建导出会话")
        }
        try await export.export(to: dest, as: .mp4)
    }
}

/// 两路流合计的进度。
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var video: (Int64, Int64) = (0, 0)
    private var audio: (Int64, Int64) = (0, 0)

    func set(video received: Int64, total: Int64) {
        lock.lock()
        video = (received, total)
        lock.unlock()
    }

    func set(audio received: Int64, total: Int64) {
        lock.lock()
        audio = (received, total)
        lock.unlock()
    }

    var received: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return video.0 + audio.0
    }

    var total: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return video.1 + audio.1
    }
}

/// 一次可续传的下载：文件已有 N 字节就带 `Range: bytes=N-` 请求，把收到的数据追加到文件末尾。
/// - 206：服务器接受了续传，追加；200：服务器不支持或忽略了 Range，清空文件从头写；
/// - 416：请求的起点已经在文件末尾之后，说明这个文件之前就下完了，直接算成功。
/// 取消（暂停）时已写入的数据留在文件里。
private final class RangeDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private let lock = NSLock()
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var total: Int64 = 0
    private var failure: Error?
    private var lastReport = Date.distantPast

    private init(destination: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func run(_ request: URLRequest, to destination: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let existing = ((try? FileManager.default.attributesOfItem(atPath: destination.path)[.size]) as? NSNumber)?.int64Value ?? 0
        var request = request
        if existing > 0 { request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range") }
        let delegate = RangeDownload(destination: destination, progress: progress)
        delegate.written = existing
        let config = NetClient.configuration(.download)
        // 串行的委托队列：响应、数据、完成按顺序到，写文件不需要再加锁。
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                delegate.lock.lock()
                delegate.continuation = cont
                delegate.lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ result: Swift.Result<Void, Error>) {
        try? handle?.close()
        handle = nil
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    /// 已经下完的标记：416 时不写任何数据，直接成功。
    private var alreadyComplete = false

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 206:
            total = written + max(0, response.expectedContentLength)
        case 200:
            // 服务器没按 Range 给：从头写。
            written = 0
            total = max(0, response.expectedContentLength)
            try? FileManager.default.removeItem(at: destination)
        case 416 where written > 0:
            alreadyComplete = true
            completionHandler(.cancel)
            return
        default:
            failure = DownloadManager.DownloadError(message: "服务器拒绝了下载（HTTP \(status)）")
            completionHandler(.cancel)
            return
        }
        if !FileManager.default.fileExists(atPath: destination.path) {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
        }
        do {
            let handle = try FileHandle(forWritingTo: destination)
            try handle.seekToEnd()
            self.handle = handle
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
        } catch {
            // 磁盘满等：停下来报错，已写的部分留着。
            failure = error
            dataTask.cancel()
            return
        }
        // 每 0.25 秒报一次，避免界面刷新过密。
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.25 else { return }
        lastReport = now
        progress(written, max(total, written))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if alreadyComplete {
            progress(written, written)
            finish(.success(()))
        } else if let failure {
            finish(.failure(failure))
        } else if let error {
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
        } else if total > 0, written < total {
            // 连接提前断开：报错，下次从 written 处续传。
            finish(.failure(DownloadManager.DownloadError(message: "连接中断，可继续下载")))
        } else {
            progress(written, max(total, written))
            finish(.success(()))
        }
    }
}
