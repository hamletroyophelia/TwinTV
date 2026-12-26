import Foundation
import Observation

/// 播完后的播放方式（对应 `AppSettings.Key.playerStrategy`，B 站视频、番剧、YouTube 共用）。
enum PlayStrategy: Int, CaseIterable, Sendable, Identifiable {
    /// 0：优先播播放清单 / 分集 / 合集，播完后接相关推荐（5 秒倒计时）。
    case recommend = 0
    /// 1：只自动连播播放清单、分 P、合集或番剧下一集，不跳相关推荐。
    case sequence = 1
    /// 2：单集循环（播完立刻从头重播）。
    case loop = 2
    /// 3：播完暂停（停在结束页，不自动倒计时）。
    case pause = 3

    var id: Int { rawValue }

    static var current: PlayStrategy {
        PlayStrategy(rawValue: UserDefaults.standard.integer(forKey: AppSettings.Key.playerStrategy)) ?? .recommend
    }

    var title: String {
        switch self {
        case .recommend: "清单与推荐"
        case .sequence: "仅清单与分集"
        case .loop: "单集循环"
        case .pause: "播完暂停"
        }
    }

    var shortTitle: String {
        switch self {
        case .recommend: "连播推荐"
        case .sequence: "顺序连播"
        case .loop: "单集循环"
        case .pause: "播完暂停"
        }
    }

    var symbol: String {
        switch self {
        case .recommend: "sparkles.rectangle.stack"
        case .sequence: "list.number"
        case .loop: "repeat.1"
        case .pause: "pause.circle"
        }
    }

    /// 自动进入下一个（5 秒倒计时）时，是否允许使用“相关推荐”作为兜底。
    var allowsRecommendFallback: Bool { self == .recommend }

    /// 播完后是否自动倒计时播放下一项（单集循环直接重播，播完暂停不自动切）。
    var autoAdvances: Bool { self == .recommend || self == .sequence }
}

/// 跨平台播放清单的一条记录：支持 B 站视频、B 站番剧/影视、YouTube 视频混合排队。
struct PlayQueueItem: Identifiable, Codable, Hashable, Sendable {
    enum Kind: Codable, Hashable, Sendable {
        case bilibiliVideo(bvid: String)
        case bilibiliSeason(seasonID: UInt64, epID: UInt64?)
        case youtube(id: String)
    }

    let id: String
    let kind: Kind
    let title: String
    let author: String
    let coverURL: String
    let durationText: String

    init(kind: Kind, title: String, author: String = "", coverURL: String = "", durationText: String = "") {
        self.kind = kind
        self.id = Self.canonicalID(for: kind)
        self.title = title
        self.author = author
        self.coverURL = coverURL
        self.durationText = durationText
    }

    init?(card: VideoCardItem) {
        let kind: Kind
        switch card.target {
        case .video(let bvid) where !bvid.isEmpty:
            kind = .bilibiliVideo(bvid: bvid)
        case .season(let id, let epID):
            kind = .bilibiliSeason(seasonID: id, epID: epID)
        case .youtube(let id) where !id.isEmpty:
            kind = .youtube(id: id)
        default:
            return nil
        }
        self.init(
            kind: kind,
            title: card.title,
            author: card.authorName.isEmpty ? card.author : card.authorName,
            coverURL: card.cover?.absoluteString ?? "",
            durationText: card.rightBottomBadge)
    }

    static func canonicalID(for kind: Kind) -> String {
        switch kind {
        case .bilibiliVideo(let bvid): "bv:\(bvid)"
        case .bilibiliSeason(let sid, let epID): epID.map { "ss:\(sid):\($0)" } ?? "ss:\(sid)"
        case .youtube(let id): "yt:\(id)"
        }
    }

    var isYouTube: Bool {
        if case .youtube = kind { return true }
        return false
    }

    var platformLabel: String {
        switch kind {
        case .bilibiliVideo: "B 站"
        case .bilibiliSeason: "番剧"
        case .youtube: "YouTube"
        }
    }

    var cover: URL? { URL(string: coverURL) }

    var cardItem: VideoCardItem {
        let target: VideoCardItem.Target = switch kind {
        case .bilibiliVideo(let bvid): .video(bvid: bvid)
        case .bilibiliSeason(let sid, let epID): .season(id: sid, epID: epID)
        case .youtube(let id): .youtube(id: id)
        }
        return VideoCardItem(
            id: "queue-\(id)", cover: cover, title: title, author: author,
            viewCount: "", danmakuCount: "", rightBottomBadge: durationText,
            reason: "", promotionMark: nil, target: target)
    }
}

/// 跨平台视频清单（播放队列）：持久化保存到 Application Support，重启后保留。
@MainActor
@Observable
final class PlayQueueStore {
    static let shared = PlayQueueStore()

    private(set) var items: [PlayQueueItem] = []
    /// 当前正在播放的清单项 ID（正在播的视频不在清单里时为 nil）。
    private(set) var currentID: String?
    private var bilibiliEnabled = true
    private var youtubeEnabled = true

    func configure(bilibili: Bool, youtube: Bool) {
        guard bilibili || youtube else { return }
        bilibiliEnabled = bilibili
        youtubeEnabled = youtube
        if loadingPlatform == .bilibili && !bilibili || loadingPlatform == .youtube && !youtube { stopFilling() }
    }

    func isEnabled(_ item: PlayQueueItem) -> Bool { item.isYouTube ? youtubeEnabled : bilibiliEnabled }

    var firstPlayable: PlayQueueItem? {
        if let pos = items.firstIndex(where: { $0.id == currentID }),
           let candidate = items[pos...].first(where: { isEnabled($0) }) { return candidate }
        return items.first { isEnabled($0) }
    }

    private(set) var filling = false
    private(set) var loadingPlatform: RecPlatform?
    private(set) var pageError: String?
    private(set) var saveError: String?
    @ObservationIgnored private var continuation: PlaylistCursor?
    @ObservationIgnored private var fillingTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var seen = Set<String>()
    private let fileURL: URL

    private struct Snapshot: Codable, Sendable {
        var items: [PlayQueueItem]
        var currentID: String?
    }

    private convenience init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(ResourcePaths.storageIdentifier, isDirectory: true)
        self.init(storageURL: dir.appendingPathComponent("play-queue.json"))
    }

    init(storageURL: URL) {
        self.fileURL = storageURL
        load()
    }

    /// First page is replaced atomically, then one save for each successful next page.
    /// Page failures do not replace a working queue or discard the continuation.
    @discardableResult
    func startPlaylist(_ cards: [VideoCardItem], next: PlaylistCursor?) -> VideoCardItem? {
        var included = Set<String>()
        let entries = cards.compactMap { card -> PlayQueueItem? in
            guard !card.isAd, let item = PlayQueueItem(card: card), isEnabled(item), included.insert(item.id).inserted else { return nil }
            return item
        }
        guard let first = entries.first else { return nil }
        stopFilling()
        items = entries
        currentID = first.id
        seen = included
        continuation = next
        if next != nil { loadingPlatform = first.isYouTube ? .youtube : .bilibili }
        save()
        retryPage()
        return first.cardItem
    }

    func retryPage() {
        guard continuation != nil, !filling else { return }
        let token = generation
        pageError = nil
        filling = true
        fillingTask = Task { [weak self] in
            while let cursor = self?.continuation, self?.generation == token {
                do {
                    let batch = try await cursor.fetch()
                    guard let self, !Task.isCancelled, generation == token else { return }
                    var additions: [PlayQueueItem] = []
                    for card in batch.cards {
                        if let item = PlayQueueItem(card: card), seen.insert(item.id).inserted {
                            additions.append(item)
                        }
                    }
                    continuation = batch.next
                    if !additions.isEmpty {
                        items.append(contentsOf: additions)
                        save()
                    }
                } catch {
                    guard let self, generation == token, !Task.isCancelled else { return }
                    if error.isCancellation {
                        continuation = nil
                        pageError = "账号已切换，已停止加载。请重新打开播单。"
                    } else {
                        pageError = "第 \(cursor.page) 页加载失败，已保留前面的内容。"
                    }
                    break
                }
            }
            guard let self, generation == token else { return }
            filling = false
            fillingTask = nil
            if continuation == nil { seen = []; loadingPlatform = nil }
        }
    }

    var canRetryPage: Bool { pageError != nil && continuation != nil }
    func waitForPages() async { await fillingTask?.value }

    func stopFilling() {
        generation += 1
        fillingTask?.cancel()
        fillingTask = nil
        continuation = nil
        loadingPlatform = nil
        filling = false
        pageError = nil
        seen = []
    }

    func waitingForNext(_ kind: PlayQueueItem.Kind) -> Bool {
        (filling || pageError != nil) && items.last(where: { isEnabled($0) })?.kind == kind
    }

    /// 追加到清单末尾；已在清单中则返回 false（不重复添加）。
    @discardableResult
    func append(_ item: PlayQueueItem) -> Bool {
        guard !items.contains(where: { $0.id == item.id }) else { return false }
        if continuation != nil { seen.insert(item.id) }
        items.append(item)
        save()
        return true
    }

    /// 排到“下一首”：插在当前播放项之后（当前不在清单里则插到队首）；已在清单里则移动到该位置。
    func playNext(_ item: PlayQueueItem) {
        guard item.id != currentID else { return }
        if continuation != nil { seen.insert(item.id) }
        if let existing = items.firstIndex(where: { $0.id == item.id }) {
            items.remove(at: existing)
        }
        if let currentID, let cur = items.firstIndex(where: { $0.id == currentID }) {
            items.insert(item, at: cur + 1)
        } else {
            items.insert(item, at: 0)
        }
        save()
    }

    func remove(id: String) {
        items.removeAll { $0.id == id }
        if currentID == id { currentID = nil }
        if items.isEmpty { stopFilling() }
        save()
    }

    func moveUp(id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), i > 0 else { return }
        items.swapAt(i, i - 1)
        save()
    }

    func moveDown(id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), i + 1 < items.count else { return }
        items.swapAt(i, i + 1)
        save()
    }

    func clear() {
        stopFilling()
        items.removeAll()
        currentID = nil
        save()
    }

    func contains(id: String) -> Bool {
        items.contains { $0.id == id }
    }

    /// 打开某个视频时同步当前位置：如果它在清单中就高亮它，不在则清除高亮。
    func markPlaying(kind: PlayQueueItem.Kind) {
        let id = PlayQueueItem.canonicalID(for: kind)
        let matched = items.contains(where: { $0.id == id }) ? id : nil
        if currentID != matched {
            currentID = matched
            save()
        }
    }

    /// 取清单中的下一项：若当前播放的视频在清单里，取它后面的那一项；若当前不在清单里且清单非空，返回 nil（不强行劫持无关视频）。
    func nextAfter(kind: PlayQueueItem.Kind) -> PlayQueueItem? {
        let id = PlayQueueItem.canonicalID(for: kind)
        guard let i = items.firstIndex(where: { $0.id == id }), i + 1 < items.count else { return nil }
        return items[(i + 1)...].first { isEnabled($0) }
    }

    private func load() {
        let snap = AtomicJSONStore.load(
            Snapshot.self,
            from: fileURL,
            default: Snapshot(items: [], currentID: nil)
        ).value
        var ids = Set<String>()
        items = snap.items.filter { $0.id == PlayQueueItem.canonicalID(for: $0.kind) && ids.insert($0.id).inserted }
        currentID = snap.currentID.flatMap { id in items.contains { $0.id == id } ? id : nil }
    }

    func retrySave() { save() }

    private func save() {
        let snap = Snapshot(items: items, currentID: currentID)
        do {
            try AtomicJSONStore.save(snap, to: fileURL)
            saveError = nil
        } catch { saveError = "清单未能写入磁盘，请检查可用空间。" }
    }
}
