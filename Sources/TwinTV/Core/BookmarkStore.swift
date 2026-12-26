import Foundation
import Observation

/// 视频时间点书签（B 站与 YouTube 通用）：记录精彩片段或学习笔记的时间戳，点击直达。
struct VideoBookmark: Codable, Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    /// 所属视频唯一键（例如 `bv:BV...`、`yt:<id>`）。
    var videoKey: String
    var title: String
    var timeSeconds: Double
    var note: String = ""
    var createdAt: Double = Date().timeIntervalSince1970
}

@MainActor
@Observable
final class BookmarkStore {
    static let shared = BookmarkStore()

    private(set) var all: [VideoBookmark] = []
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let io = DispatchQueue(label: "com.wiliwili.mac.bookmarks.io", qos: .utility)

    convenience init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(ResourcePaths.storageIdentifier, isDirectory: true)
        self.init(storageURL: dir.appendingPathComponent("bookmarks.json"))
    }

    init(storageURL: URL) {
        self.fileURL = storageURL
        self.all = AtomicJSONStore.load([VideoBookmark].self, from: storageURL, default: []).value
    }

    func bookmarks(for videoKey: String) -> [VideoBookmark] {
        all.filter { $0.videoKey == videoKey }.sorted { $0.timeSeconds < $1.timeSeconds }
    }

    @discardableResult
    func add(videoKey: String, title: String, timeSeconds: Double, note: String = "") -> VideoBookmark {
        let clamped = max(0, timeSeconds.isFinite ? timeSeconds : 0)
        let bookmark = VideoBookmark(
            videoKey: videoKey,
            title: title,
            timeSeconds: clamped,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        all.append(bookmark)
        save()
        return bookmark
    }

    func updateNote(id: String, note: String) {
        guard let idx = all.firstIndex(where: { $0.id == id }) else { return }
        all[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        save()
    }

    func remove(id: String) {
        all.removeAll { $0.id == id }
        save()
    }

    func clear(for videoKey: String) {
        all.removeAll { $0.videoKey == videoKey }
        save()
    }

    func flush() { io.sync {} }

    static func videoKey(bvid: String, page: VideoPage?) -> String {
        // Keep legacy single-part bookmarks and distinguish all subsequent parts by stable cid.
        guard let page, page.page > 1 else { return "bv:\(bvid)" }
        return "bv:\(bvid):\(page.cid)"
    }

    @discardableResult
    func mark(key: String, title: String, time: Double, note: String = "") -> String {
        guard time.isFinite, time >= 0, time < Double(Int.max) else { return "播放位置还未就绪" }
        let bookmark = add(videoKey: key, title: title, timeSeconds: time, note: note)
        return "已记录书签 \(TwinFormat.sec2Time(Int(bookmark.timeSeconds)))"
    }

    private func save() {
        let snapshot = all
        let url = fileURL
        io.async {
            try? AtomicJSONStore.save(snapshot, to: url)
        }
    }
}

/// 播放器 A-B 片段循环状态机（B 站与 YouTube 共用）：
/// 三段式一键循环：未开启 → 设 A 点 → 设 B 点（自动保证 A < B 且至少 0.5 秒）→ 清除。
struct ABLoopState: Equatable, Sendable {
    var start: Double?
    var end: Double?

    var isLooping: Bool { start != nil && end != nil }
    var hasMark: Bool { start != nil }

    /// 根据当前播放位置推进一次标记，返回面向用户的简短提示文案。
    @discardableResult
    mutating func mark(at currentTime: Double) -> String {
        let t = max(0, currentTime.isFinite ? currentTime : 0)
        if start == nil {
            start = t
            end = nil
            return "已设 A 点 \(TwinFormat.sec2Time(Int(t)))，再按一次设 B 点"
        }
        if let a = start, end == nil {
            let low = min(a, t)
            let high = max(a, t)
            if high - low < 0.5 {
                clear()
                return "A-B 间隔过短，已取消循环"
            }
            start = low
            end = high
            return "A-B 循环：\(TwinFormat.sec2Time(Int(low))) – \(TwinFormat.sec2Time(Int(high)))"
        }
        clear()
        return "已关闭 A-B 循环"
    }

    mutating func clear() {
        start = nil
        end = nil
    }

    /// 播放进度到达或越过 B 点时返回应跳回的 A 点秒数，否则返回 nil。
    func loopTarget(for currentTime: Double) -> Double? {
        guard let a = start, let b = end, currentTime.isFinite, currentTime >= b else { return nil }
        return a
    }

    var shortLabel: String {
        if let a = start, let b = end {
            return "循环 \(TwinFormat.sec2Time(Int(a)))–\(TwinFormat.sec2Time(Int(b)))"
        }
        if let a = start {
            return "A \(TwinFormat.sec2Time(Int(a))) · 设 B"
        }
        return "A-B 循环"
    }
}
