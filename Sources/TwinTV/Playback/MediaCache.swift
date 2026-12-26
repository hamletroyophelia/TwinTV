import CryptoKit
import Foundation

/// 播放缓存：把经本机转发服务器取到的点播分段存到磁盘，重看、往回拖、下次再打开同一个视频时直接读本地，不再走网络。
///
/// - 键：流文件在 CDN 上的路径（不含会过期的签名参数）+ 请求的字节范围。HLS 的分段边界来自 SIDX，
///   同一个视频同一档清晰度每次请求的范围都一样，所以命中率高。
/// - 只缓存点播；直播不缓存。
/// - 容量上限在设置里选；超出时按最近使用时间从旧到新删除（LRU）。读取命中会刷新文件的修改时间。
/// - 文件放在系统的 Caches 目录，磁盘紧张时系统也可能清掉，不影响使用。
///
/// 线程：`read` 可在任意线程同步调用（转发服务器的队列上）；写入与清理在自己的串行队列。
final class MediaCache: @unchecked Sendable {
    static let shared = MediaCache()

    static let enabledKey = "cache.media.enabled"
    /// 上限（MB）。
    static let limitKey = "cache.media.limitMB"
    /// 单个分段超过这个大小就不缓存（整段 MP4 的老视频、异常的大范围请求）。
    static let maxEntryBytes = 48 << 20

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [enabledKey: true, limitKey: 2048])
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var limitBytes: Int64 { Int64(max(256, UserDefaults.standard.integer(forKey: limitKey))) << 20 }

    struct Entry {
        /// 响应头 Content-Range 的值，例如 “bytes 0-1023/204800”。
        let contentRange: String
        let body: Data
    }

    private let directory: URL
    private let io = DispatchQueue(label: "twintv.media-cache", qos: .utility)
    /// 已知占用（字节）；启动后第一次写入前扫描一次目录得到，之后增量维护。只在 io 上访问。
    private var knownSize: Int64 = -1
    private let statsLock = NSLock()
    private var hits = 0
    private var misses = 0

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = base
            .appendingPathComponent(ResourcePaths.storageIdentifier, isDirectory: true)
            .appendingPathComponent("media", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func key(path: String, range: String) -> String {
        let digest = SHA256.hash(data: Data("\(path)|\(range)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ key: String) -> URL { directory.appendingPathComponent(key) }

    /// 异步读取缓存，避免在转发服务器的串行队列上同步读磁盘阻塞其他连接。
    func readAsync(_ key: String, completion: @escaping @Sendable (Entry?) -> Void) {
        io.async { [self] in completion(read(key)) }
    }

    /// 文件格式：4 字节大端的头长度 + 头（Content-Range 文本）+ 数据。
    func read(_ key: String) -> Entry? {
        let url = file(key)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 4 else {
            count(hit: false)
            return nil
        }
        let length = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length < 256, data.count > 4 + length,
            let header = String(data: data.subdata(in: 4..<(4 + length)), encoding: .utf8)
        else {
            count(hit: false)
            return nil
        }
        count(hit: true)
        // 刷新修改时间，供 LRU 排序。
        io.async { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }
        // 直接返回 mmap 切片，避免把最多 48 MB 分段再拷贝一份到堆内存。
        return Entry(contentRange: header, body: data[(4 + length)..<data.count])
    }

    func write(_ key: String, contentRange: String, body: Data) {
        guard !body.isEmpty, body.count <= Self.maxEntryBytes else { return }
        let url = file(key)
        io.async { [self] in
            let header = Data(contentRange.utf8)
            var prefix = Data(capacity: 4 + header.count)
            withUnsafeBytes(of: UInt32(header.count).bigEndian) { prefix.append(contentsOf: $0) }
            prefix.append(header)
            let totalBytes = Int64(prefix.count + body.count)
            let existed = FileManager.default.fileExists(atPath: url.path)
            let tmp = directory.appendingPathComponent(".\(key).\(UUID().uuidString).tmp")
            do {
                guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else { return }
                let handle = try FileHandle(forWritingTo: tmp)
                do {
                    try handle.write(contentsOf: prefix)
                    try handle.write(contentsOf: body)
                    try handle.close()
                } catch {
                    try? handle.close()
                    try? FileManager.default.removeItem(at: tmp)
                    return
                }
                if rename(tmp.path, url.path) != 0 {
                    try? FileManager.default.removeItem(at: tmp)
                    return
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                return
            }
            if knownSize < 0 { knownSize = scan().total } else if !existed { knownSize += totalBytes }
            if knownSize > Self.limitBytes { trim(to: Self.limitBytes * 9 / 10) }
        }
    }

    private func scan() -> (total: Int64, files: [(url: URL, size: Int64, date: Date)]) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        var total: Int64 = 0
        var files: [(URL, Int64, Date)] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let size = Int64(values?.fileSize ?? 0)
            total += size
            files.append((url, size, values?.contentModificationDate ?? .distantPast))
        }
        return (total, files)
    }

    /// 从最久没用的开始删，直到不超过 `target`。只在 io 上调用。
    private func trim(to target: Int64) {
        let snapshot = scan()
        var total = snapshot.total
        for file in snapshot.files.sorted(by: { $0.date < $1.date }) where total > target {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
        knownSize = total
    }

    /// 当前占用（字节）。
    func usage() async -> Int64 {
        await withCheckedContinuation { cont in
            io.async { [self] in
                let total = scan().total
                knownSize = total
                cont.resume(returning: total)
            }
        }
    }

    /// 调小上限后立即按新上限清理。
    func applyLimit() {
        io.async { [self] in
            if scan().total > Self.limitBytes { trim(to: Self.limitBytes * 9 / 10) }
        }
    }

    func clear() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            io.async { [self] in
                for file in scan().files { try? FileManager.default.removeItem(at: file.url) }
                knownSize = 0
                cont.resume()
            }
        }
    }

    private func count(hit: Bool) {
        statsLock.lock()
        if hit { hits += 1 } else { misses += 1 }
        statsLock.unlock()
    }

    /// 本次启动以来的命中 / 未命中次数。
    var stats: (hits: Int, misses: Int) {
        statsLock.lock()
        defer { statsLock.unlock() }
        return (hits, misses)
    }
}
