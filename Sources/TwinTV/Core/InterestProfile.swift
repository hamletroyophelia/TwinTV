import Foundation

// 兴趣画像与推荐调节（思路来自 fept-2024/Bilibili-Preference-Plugin，MIT）。
//
// 那个浏览器插件做三件事：在视频页记录“分区 + UP 主”、按天聚合成兴趣画像、按某个画像（历史某天 / 预设 / 随机）
// “更改推荐算法”。它更改推荐的办法是向 bilibili.com/account/history、/account/setting 发请求，这两个接口并不存在，
// 实际不起作用。这里保留有用的部分——本机画像、历史时期、预设、破除茧房——并让它真的生效：
// 不去欺骗服务端，而是在客户端按画像从排行榜、搜索、相关推荐取内容，和官方推荐流混排（见 Presenter/Recommender.swift）。
//
// 所有数据只存在本机（Application Support/<bundle>/interest-log.json），不上传。

enum RecPlatform: String, Codable, Sendable, CaseIterable {
    case bilibili, youtube

    var name: String { self == .bilibili ? "哔哩哔哩" : "YouTube" }
    /// 作者的叫法。
    var authorNoun: String { self == .bilibili ? "UP 主" : "频道" }
}

/// All three recommendation stores take one snapshot of the active identity per operation.
/// Inject an empty set for legacy fixtures and private test stores.
final class RecommendationIdentities: @unchecked Sendable {
    static let shared = RecommendationIdentities([.bilibili: "bili-guest", .youtube: "yt-guest"])
    private let lock = NSLock()
    private var scopes: [RecPlatform: String]
    init(_ scopes: [RecPlatform: String] = [:]) { self.scopes = scopes }

    func scope(_ platform: RecPlatform) -> String? { lock.withLock { scopes[platform] } }
    func select(_ scope: String, for platform: RecPlatform) {
        lock.withLock { scopes[platform] = scope }
    }
}

/// 一次观看。
struct WatchEvent: Codable, Sendable, Hashable {
    var platform: RecPlatform
    /// bvid / YouTube 视频编号。
    var id: String
    /// B 站分区名（tname）；YouTube 没有，留空。
    var category = ""
    var author = ""
    /// mid / 频道编号。
    var authorID = ""
    var tags: [String] = []
    var time: Double = Date().timeIntervalSince1970
    /// 看了多少（0–1）；不知道时为 nil。点开就关的视频在画像里权重很低。
    var watched: Double?
    /// 累计观看时长（秒）；旧记录没有时为 nil。
    var watchSeconds: Double? = nil
    /// 视频总时长（秒）；用于时长偏好自适应与时长权重计算。
    var durationSeconds: Double? = nil
    /// 观看/复看次数（默认 1）；同一视频再次打开会递增。
    var watchCount: Int? = nil
    /// 本机互动。用可选值，旧的兴趣日志里没有这些字段时仍能解码。
    var liked: Bool? = nil
    var coined: Bool? = nil
    var favorited: Bool? = nil
    /// 历史版本缺少归属，保留原始记录，不归入任何新身份。
    var identity: String? = nil

    /// 实际有效观看时长（秒）：优先取记录的 `watchSeconds`，否则用 `watched * durationSeconds` 估算。
    var effectiveWatchSeconds: Double? {
        if let sec = watchSeconds, sec.isFinite, sec > 0 { return sec }
        if let w = watched, let d = durationSeconds, w.isFinite, d.isFinite, w > 0, d > 0 {
            return min(d, max(0, w) * d)
        }
        return nil
    }

    /// 这次观看在画像里的权重：完成度（没看几秒 0.2 → 看完 1；未知 0.7）× 观看时长因子 × 复看次数因子 × 互动（点赞/投币/收藏）× 时间衰减。
    func weight(
        now: Double,
        halfLife: Double?,
        watchTimeWeight: Double = 1.0,
        watchCountWeight: Double = 1.0
    ) -> Double {
        let engagement = watched.map { 0.2 + 0.8 * min(1, max(0, $0)) } ?? 0.7
        let clampedTimeWeight = max(0, min(2, watchTimeWeight))
        let clampedCountWeight = max(0, min(2, watchCountWeight))
        let durationFactor: Double = if let sec = effectiveWatchSeconds, sec > 0 {
            1.0 + min(0.85, log1p(sec / 90.0) * 0.28) * clampedTimeWeight
        } else {
            1.0
        }
        let reps = max(1, watchCount ?? 1)
        let repeatFactor = 1.0 + min(1.0, Double(reps - 1) * 0.35) * clampedCountWeight
        var boost = 1.0
        if liked == true { boost += 0.6 }
        if coined == true { boost += 0.9 }
        if favorited == true { boost += 1.1 }
        let scored = engagement * durationFactor * repeatFactor * boost
        guard let halfLife, halfLife > 0 else { return scored }
        let days = max(0, now - time) / 86400
        return scored * pow(0.5, days / halfLife)
    }
}

/// 某段时间的兴趣画像：分区、作者、标签的观看次数（多的在前）、博主亲和度模型，以及看过的视频（新的在前）。
struct InterestProfile: Sendable, Equatable {
    struct Entry: Sendable, Equatable, Identifiable {
        var name: String
        var count: Int
        /// 时间衰减之后的权重。旧调用方只填次数时为 0，打分会退回用次数。
        var score: Double = 0
        var id: String { name }
    }

    /// 单个博主的细粒度亲和度：综合时间衰减权重、累计观看时长、观看/复看次数、跨天复看忠诚度与平均完播率，并保留 `authorID` 供直拉投稿。
    struct CreatorAffinity: Sendable, Equatable, Identifiable {
        var name: String
        var authorID: String
        var watchCount: Int
        var score: Double
        var avgCompletion: Double?
        var totalWatchSeconds: Double = 0
        var lastWatched: Double
        var activeDays: Int
        var id: String { name }

        var completionPercent: Int? {
            avgCompletion.map { Int((min(1, max(0, $0)) * 100).rounded()) }
        }
    }

    var categories: [Entry] = []
    var authors: [Entry] = []
    var creatorAffinities: [CreatorAffinity] = []
    var tags: [Entry] = []
    var videoIDs: [String] = []
    var total = 0
    /// 本画像周期内累计有效观看时长（秒）与平均单次观看时长（秒）。
    var totalWatchSeconds: Double = 0
    var averageWatchSeconds: Double? = nil

    var isEmpty: Bool { total == 0 }

    init() {}

    /// - Parameter halfLife: 时间衰减的半衰期（天）。给了就按“越近、看得越完整越重要”排序；
    ///   nil 时不衰减（时光机看某个月的画像时用）。显示的次数始终是真实次数。
    init(
        events: [WatchEvent],
        halfLife: Double? = nil,
        now: Double = Date().timeIntervalSince1970,
        watchTimeWeight: Double = 1.0,
        watchCountWeight: Double = 1.0
    ) {
        total = events.reduce(0) { $0 + max(1, $1.watchCount ?? 1) }
        var watchSecSum = 0.0
        var watchSecSamples = 0
        for e in events {
            if let sec = e.effectiveWatchSeconds, sec > 0 {
                watchSecSum += sec
                watchSecSamples += 1
            }
        }
        totalWatchSeconds = watchSecSum
        averageWatchSeconds = watchSecSamples > 0 ? watchSecSum / Double(watchSecSamples) : nil
        let weighted = events.map {
            ($0, $0.weight(now: now, halfLife: halfLife, watchTimeWeight: watchTimeWeight, watchCountWeight: watchCountWeight))
        }
        categories = Self.count(weighted.map { ([$0.0.category], $0.1) })
        creatorAffinities = Self.buildCreatorAffinities(weighted)
        authors = creatorAffinities.map { Entry(name: $0.name, count: $0.watchCount) }
        tags = Self.count(weighted.map { ($0.0.tags, $0.1) })
        // 种子视频：先看得认真的、再按时间；点开就关的排在最后。
        var seen = Set<String>()
        videoIDs = weighted
            .sorted { a, b in
                let ea = (a.0.watched ?? 0.5) >= 0.2, eb = (b.0.watched ?? 0.5) >= 0.2
                return ea != eb ? ea : a.0.time > b.0.time
            }
            .map(\.0.id).filter { seen.insert($0).inserted }
    }

    /// 计算每个观看博主的综合亲和度：
    /// 基础分（时间衰减 × 单次完播 × 时长 × 次数）× 跨天复看忠诚系数 × 平均完播质量修正（高完播加权、频繁点开即关降权）。
    private static func buildCreatorAffinities(_ weighted: [(WatchEvent, Double)]) -> [CreatorAffinity] {
        struct Acc {
            var authorID = ""
            var count = 0
            var baseScore = 0.0
            var completionSum = 0.0
            var completionCount = 0
            var totalWatchSeconds = 0.0
            var lastWatched = 0.0
            var days = Set<String>()
        }
        var map: [String: Acc] = [:]
        for (event, weight) in weighted where !event.author.isEmpty {
            var acc = map[event.author] ?? Acc()
            if !event.authorID.isEmpty, event.time >= acc.lastWatched || acc.authorID.isEmpty {
                acc.authorID = event.authorID
            }
            acc.count += max(1, event.watchCount ?? 1)
            acc.baseScore += weight
            if let sec = event.effectiveWatchSeconds, sec > 0 {
                acc.totalWatchSeconds += sec
            }
            if let w = event.watched, w.isFinite {
                acc.completionSum += min(1, max(0, w))
                acc.completionCount += 1
            }
            if event.time > acc.lastWatched { acc.lastWatched = event.time }
            acc.days.insert(InterestStore.dayKey(event.time))
            map[event.author] = acc
        }
        return map.map { name, acc in
            let avgCompletion = acc.completionCount > 0 ? acc.completionSum / Double(acc.completionCount) : nil
            let activeDays = max(1, acc.days.count)
            // 跨多天复看比单日连点更能代表长期喜爱的博主。
            let loyaltyFactor = 1.0 + min(0.6, Double(activeDays - 1) * 0.2)
            let qualityFactor: Double
            if let avg = avgCompletion {
                if avg >= 0.75 {
                    qualityFactor = 1.15
                } else if avg < 0.25, acc.completionCount >= 2 {
                    qualityFactor = 0.6
                } else {
                    qualityFactor = 1.0
                }
            } else {
                qualityFactor = 1.0
            }
            return CreatorAffinity(
                name: name,
                authorID: acc.authorID,
                watchCount: acc.count,
                score: acc.baseScore * loyaltyFactor * qualityFactor,
                avgCompletion: avgCompletion,
                totalWatchSeconds: acc.totalWatchSeconds,
                lastWatched: acc.lastWatched,
                activeDays: activeDays)
        }
        .sorted { a, b in
            if abs(a.score - b.score) > 0.0001 { return a.score > b.score }
            if a.watchCount != b.watchCount { return a.watchCount > b.watchCount }
            return a.name < b.name
        }
    }

    private static func count(_ groups: [([String], Double)]) -> [Entry] {
        var counts: [String: Int] = [:]
        var scores: [String: Double] = [:]
        for (names, weight) in groups {
            for name in names where !name.isEmpty {
                counts[name, default: 0] += 1
                scores[name, default: 0] += weight
            }
        }
        return counts.map { Entry(name: $0.key, count: $0.value, score: scores[$0.key] ?? 0) }
            .sorted {
                let a = scores[$0.name] ?? 0, b = scores[$1.name] ?? 0
                return a != b ? a > b : $0.name < $1.name
            }
    }
}

/// 有观看记录的一个月份（“时光机”可选的时期）。
struct InterestPeriod: Sendable, Hashable, Identifiable {
    /// “2026-11”。
    var key: String
    var count: Int
    var id: String { key }

    var title: String {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]) else { return key }
        return "\(parts[0]) 年 \(month) 月"
    }
}

/// 本机观看记录。线程安全；写盘在后台串行队列。
final class InterestStore: @unchecked Sendable {
    static let shared = InterestStore(identities: .shared)
    private let identities: RecommendationIdentities
    /// 是否记录（设置里可关），默认开。
    static let collectKey = "recommend.collect"
    /// 记录变化时发出（界面刷新画像）。
    static let didChange = Notification.Name("InterestStoreDidChange")

    private static let limit = 4000
    private let lock = NSLock()
    private var events: [WatchEvent] = []
    private var loaded = false
    private let io = DispatchQueue(label: "interest-store", qos: .utility)
    private let customFileURL: URL?

    init(storageURL: URL? = nil, identities: RecommendationIdentities = .init()) {
        self.identities = identities
        self.customFileURL = storageURL
    }

    private var fileURL: URL {
        if let customFileURL { return customFileURL }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(ResourcePaths.storageIdentifier, isDirectory: true)
        return dir.appendingPathComponent("interest-log.json")
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        events = AtomicJSONStore.load([WatchEvent].self, from: fileURL, default: []).value
    }

    /// 必须在持有 `lock` 时调用：按锁顺序入队到串行队列，避免并发更新时旧快照覆盖新快照。
    private func enqueueSaveLocked(_ snapshot: [WatchEvent]) {
        let url = fileURL
        io.async {
            try? AtomicJSONStore.save(snapshot, to: url)
        }
    }

    /// 等待所有挂起的后台写盘完成（供测试与优雅退出使用）。
    func flush() { io.sync {} }
    func flushForTesting() { flush() }

    /// 记录一次观看。同一天内紧接的元数据补全直接合并；超过 15 秒再次打开同一视频则累计观看次数。
    func record(_ event: WatchEvent, scope: String? = nil) {
        guard UserDefaults.standard.object(forKey: Self.collectKey) as? Bool ?? true, !event.id.isEmpty else { return }
        lock.lock()
        loadIfNeeded()
        let current = identities.scope(event.platform)
        guard scope == nil || scope == current else { lock.unlock(); return }
        var event = event
        event.identity = current
        let day = Self.dayKey(event.time)
        if let i = events.lastIndex(where: { $0.platform == event.platform && $0.identity == current && $0.id == event.id && Self.dayKey($0.time) == day }) {
            let prev = events[i]
            var merged = event
            let isReopen = (event.time - prev.time) > 15
            merged.time = isReopen ? event.time : prev.time
            merged.watched = prev.watched
            merged.watchSeconds = max(prev.watchSeconds ?? 0, event.watchSeconds ?? 0) > 0
                ? max(prev.watchSeconds ?? 0, event.watchSeconds ?? 0)
                : nil
            merged.durationSeconds = event.durationSeconds ?? prev.durationSeconds
            merged.watchCount = max(1, prev.watchCount ?? 1) + (isReopen ? 1 : 0)
            if prev.liked == true { merged.liked = true }
            if prev.coined == true { merged.coined = true }
            if prev.favorited == true { merged.favorited = true }
            events[i] = merged
        } else {
            var initial = event
            if initial.watchCount == nil { initial.watchCount = 1 }
            events.append(initial)
            if events.count > Self.limit { events.removeFirst(events.count - Self.limit) }
        }
        enqueueSaveLocked(events)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// 更新观看完成度与累计观看时长（播放中定期调用）；只增不减。
    func updateProgress(
        _ platform: RecPlatform,
        id: String,
        fraction: Double,
        watchedSeconds: Double? = nil,
        durationSeconds: Double? = nil,
        scope: String? = nil
    ) {
        guard UserDefaults.standard.object(forKey: Self.collectKey) as? Bool ?? true, fraction.isFinite else { return }
        lock.lock()
        loadIfNeeded()
        let current = identities.scope(platform)
        guard scope == nil || scope == current else { lock.unlock(); return }
        if let i = events.lastIndex(where: { $0.platform == platform && $0.identity == current && $0.id == id }) {
            var changed = false
            if fraction > (events[i].watched ?? 0) + 0.05 {
                events[i].watched = min(1, fraction)
                changed = true
            }
            if let dur = durationSeconds, dur.isFinite, dur > 0, events[i].durationSeconds == nil {
                events[i].durationSeconds = dur
                changed = true
            }
            let effectiveDur = durationSeconds ?? events[i].durationSeconds
            let secCandidate = watchedSeconds ?? effectiveDur.map { min(1, max(0, fraction)) * $0 }
            if let sec = secCandidate, sec.isFinite, sec > (events[i].watchSeconds ?? 0) + 5 {
                events[i].watchSeconds = sec
                changed = true
            }
            if changed { enqueueSaveLocked(events) }
        }
        lock.unlock()
    }

    /// 把点赞 / 投币 / 收藏写进该视频最近一条观看记录。没有记录时补一条，避免互动信号丢掉。
    /// 传入 nil 的项保持原样。只写本机兴趣日志。
    func markInteraction(
        _ platform: RecPlatform, id: String, liked: Bool? = nil, coined: Bool? = nil, favorited: Bool? = nil, scope: String? = nil
    ) {
        guard UserDefaults.standard.object(forKey: Self.collectKey) as? Bool ?? true, !id.isEmpty else { return }
        guard liked != nil || coined != nil || favorited != nil else { return }
        lock.lock()
        loadIfNeeded()
        let current = identities.scope(platform)
        guard scope == nil || scope == current else { lock.unlock(); return }
        if let i = events.lastIndex(where: { $0.platform == platform && $0.identity == current && $0.id == id }) {
            if let liked { events[i].liked = liked }
            if let coined { events[i].coined = coined }
            if let favorited { events[i].favorited = favorited }
        } else {
            var event = WatchEvent(platform: platform, id: id)
            event.identity = current
            event.liked = liked
            event.coined = coined
            event.favorited = favorited
            events.append(event)
            if events.count > Self.limit { events.removeFirst(events.count - Self.limit) }
        }
        enqueueSaveLocked(events)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func events(_ platform: RecPlatform) -> [WatchEvent] {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        let identity = identities.scope(platform)
        return events.filter { $0.platform == platform && $0.identity == identity }
    }

    /// 最近 `days` 天的画像；`days` 为 nil 时是全部记录。
    func profile(_ platform: RecPlatform, days: Int? = nil) -> InterestProfile {
        var list = events(platform)
        if let days {
            let since = Date().timeIntervalSince1970 - Double(days) * 86400
            list = list.filter { $0.time >= since }
        }
        let rankCfg = BiliFeedRanker.Config.current
        // “最近的画像”按 14 天半衰期衰减：上周常看的比上个月常看的更重要。
        return InterestProfile(
            events: list,
            halfLife: days == nil ? nil : 14,
            watchTimeWeight: rankCfg.watchTimeWeight,
            watchCountWeight: rankCfg.watchCountWeight)
    }

    /// “我的画像”：优先最近 30 天；最近看得太少时用全部记录。
    func currentProfile(_ platform: RecPlatform) -> InterestProfile {
        let recent = profile(platform, days: 30)
        return recent.total >= 5 ? recent : profile(platform)
    }

    /// 本地观看统计摘要（近 7/30 天观看数、平均完播率、最活跃时段）。
    func watchStats(_ platform: RecPlatform, now: TimeInterval = Date().timeIntervalSince1970) -> WatchStats {
        WatchStats.summarize(events: events(platform), now: now)
    }

    /// 某个月的画像。
    func profile(_ platform: RecPlatform, period key: String) -> InterestProfile {
        InterestProfile(events: events(platform).filter { Self.monthKey($0.time) == key })
    }

    /// 有记录的月份，新的在前。
    func periods(_ platform: RecPlatform) -> [InterestPeriod] {
        var counts: [String: Int] = [:]
        for event in events(platform) { counts[Self.monthKey(event.time), default: 0] += 1 }
        return counts.map { InterestPeriod(key: $0.key, count: $0.value) }.sorted { $0.key > $1.key }
    }

    /// 清除一个平台的画像数据。
    func clear(_ platform: RecPlatform, scope: String? = nil) {
        lock.lock()
        loadIfNeeded()
        let identity = scope ?? identities.scope(platform)
        events.removeAll { $0.platform == platform && $0.identity == identity }
        enqueueSaveLocked(events)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private static func components(_ time: Double) -> DateComponents {
        Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: time))
    }

    static func monthKey(_ time: Double) -> String {
        let c = components(time)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    static func dayKey(_ time: Double) -> String {
        let c = components(time)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - 推荐方式

/// 推荐方式。
enum RecMode: String, CaseIterable, Sendable, Hashable {
    /// 平台自己的推荐，不做调整。
    case official
    /// 按最近的兴趣画像加强。
    case profile
    /// 专门针对常看与星标博主拉取新作与相关内容。
    case creators
    /// 回到某个月的兴趣（“时光机”）。
    case period
    /// 预设频道（科技、历史……）。
    case preset
    /// 破除信息茧房：避开常看的分区与作者，换一批没怎么看过的。
    case explore

    var title: String {
        switch self {
        case .official: "官方推荐"
        case .profile: "我的画像"
        case .creators: "常看博主"
        case .period: "时光机"
        case .preset: "预设频道"
        case .explore: "破除茧房"
        }
    }

    var caption: String {
        switch self {
        case .official: "平台原样的推荐，不做调整"
        case .profile: "按最近常看的分区、博主和看过的视频加强"
        case .creators: "优先拉取常看与星标博主的新作及相似内容"
        case .period: "回到某个月的兴趣，看看那时会被推荐什么"
        case .preset: "只看某一类内容：科技、历史、游戏……"
        case .explore: "避开常看的内容，每次刷新换几个没怎么看过的领域"
        }
    }

    var icon: String {
        switch self {
        case .official: "sparkles"
        case .profile: "person.crop.circle.badge.checkmark"
        case .creators: "person.2.wave.2"
        case .period: "clock.arrow.circlepath"
        case .preset: "square.grid.2x2"
        case .explore: "shuffle"
        }
    }
}

/// 用户主动星标「优先推荐」的博主列表（按平台分存本机 UserDefaults，不上传）。
final class CreatorPreferenceStore: @unchecked Sendable {
    static let shared = CreatorPreferenceStore(identities: .shared)
    private let identities: RecommendationIdentities

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let keyPrefix: String

    init(defaults: UserDefaults = .standard, keyPrefix: String = "recommend.boostedCreators.",
         identities: RecommendationIdentities = .init()) {
        self.identities = identities
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    private func storageKey(_ platform: RecPlatform) -> String {
        keyPrefix + platform.rawValue + (identities.scope(platform).map { "." + $0 } ?? "")
    }

    func boostedAuthors(_ platform: RecPlatform) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return defaults.stringArray(forKey: storageKey(platform)) ?? []
    }

    func boostedSet(_ platform: RecPlatform) -> Set<String> {
        Set(boostedAuthors(platform))
    }

    func isBoosted(_ author: String, platform: RecPlatform) -> Bool {
        guard !author.isEmpty else { return false }
        return boostedSet(platform).contains(author)
    }

    @discardableResult
    func toggleBoost(_ author: String, platform: RecPlatform) -> Bool {
        let name = author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        lock.lock()
        let key = storageKey(platform)
        var list = defaults.stringArray(forKey: key) ?? []
        let added: Bool
        if let idx = list.firstIndex(of: name) {
            list.remove(at: idx)
            added = false
        } else {
            list.insert(name, at: 0)
            if list.count > 60 { list.removeLast(list.count - 60) }
            added = true
        }
        defaults.set(list, forKey: key)
        lock.unlock()
        NotificationCenter.default.post(name: InterestStore.didChange, object: nil)
        return added
    }

    func clear(_ platform: RecPlatform) {
        lock.lock()
        defaults.removeObject(forKey: storageKey(platform))
        lock.unlock()
        NotificationCenter.default.post(name: InterestStore.didChange, object: nil)
    }
}

/// 预设频道：B 站用排行榜分区 + 搜索关键词，YouTube 用搜索词。
struct RecPreset: Sendable, Hashable, Identifiable {
    var name: String
    var icon: String
    /// 排行榜分区 rid（见 RankZone）；没有对应分区时为空。
    var biliZones: [Int] = []
    var biliKeywords: [String]
    var youtubeQueries: [String]
    var id: String { name }

    static let all: [RecPreset] = [
        .init(name: "科技", icon: "cpu", biliZones: [188], biliKeywords: ["数码评测", "人工智能", "编程", "硬件"],
              youtubeQueries: ["technology review", "AI explained", "programming tutorial", "gadgets"]),
        .init(name: "知识", icon: "book", biliZones: [36], biliKeywords: ["科普", "纪录片", "经济学", "心理学"],
              youtubeQueries: ["science explained", "documentary", "how it works", "economics explained"]),
        .init(name: "历史", icon: "building.columns", biliKeywords: ["历史", "中国史", "世界史", "考古"],
              youtubeQueries: ["history documentary", "ancient history", "world history explained"]),
        .init(name: "军事", icon: "shield", biliKeywords: ["军事", "武器装备", "战争史", "航空航天"],
              youtubeQueries: ["military history", "defense technology", "aviation documentary"]),
        .init(name: "生活", icon: "house", biliZones: [160], biliKeywords: ["vlog", "日常", "家居", "旅行"],
              youtubeQueries: ["daily vlog", "home makeover", "travel vlog"]),
        .init(name: "美食", icon: "fork.knife", biliZones: [211], biliKeywords: ["美食", "做饭", "探店"],
              youtubeQueries: ["cooking", "street food", "recipe"]),
        .init(name: "游戏", icon: "gamecontroller", biliZones: [4], biliKeywords: ["单机游戏", "游戏实况", "电竞"],
              youtubeQueries: ["gameplay", "game review", "esports highlights"]),
        .init(name: "娱乐", icon: "theatermasks", biliZones: [5], biliKeywords: ["综艺", "搞笑", "脱口秀"],
              youtubeQueries: ["comedy", "talk show", "stand up comedy"]),
        .init(name: "音乐", icon: "music.note", biliZones: [3], biliKeywords: ["音乐现场", "翻唱", "乐器演奏"],
              youtubeQueries: ["live music", "music video", "cover song"]),
        .init(name: "动画", icon: "sparkles.tv", biliZones: [1], biliKeywords: ["动画", "MAD", "番剧解说"],
              youtubeQueries: ["anime", "animation short film", "anime review"]),
        .init(name: "运动", icon: "figure.run", biliZones: [234], biliKeywords: ["健身", "篮球", "足球"],
              youtubeQueries: ["sports highlights", "workout", "football highlights"]),
        .init(name: "影视", icon: "film", biliZones: [181], biliKeywords: ["电影解说", "影评", "剧集"],
              youtubeQueries: ["movie review", "film essay", "official trailer"]),
    ]

    static func named(_ name: String) -> RecPreset { all.first { $0.name == name } ?? all[0] }
}

/// 一个平台当前的推荐设置（存 UserDefaults，键按平台区分）。
struct RecConfig: Sendable, Equatable {
    var mode: RecMode = .official
    var preset = RecPreset.all[0].name
    /// 时光机选中的月份；空 = 最早有记录的月份。
    var period = ""
    /// 强度 0–100：一页里有多少来自所选方式，其余是官方推荐。100 = 完全不用官方推荐。
    var strength = 60

    static func key(_ name: String, _ platform: RecPlatform) -> String { "recommend.\(platform.rawValue).\(name)" }

    static func current(_ platform: RecPlatform) -> RecConfig {
        let d = UserDefaults.standard
        var c = RecConfig()
        c.mode = RecMode(rawValue: d.string(forKey: key("mode", platform)) ?? "") ?? .official
        c.preset = d.string(forKey: key("preset", platform)) ?? c.preset
        c.period = d.string(forKey: key("period", platform)) ?? ""
        c.strength = (d.object(forKey: key("strength", platform)) as? Int).map { min(100, max(10, $0)) } ?? 60
        return c
    }

    /// 设置变化时不同的字符串（界面据此重建推荐流）。
    var signature: String { "\(mode.rawValue)|\(preset)|\(period)|\(strength)" }
}

/// 本地观看习惯统计摘要（纯值类型，不上传任何数据）。
struct WatchStats: Sendable, Equatable {
    var last7DaysCount: Int = 0
    var last30DaysCount: Int = 0
    var totalWatchCount: Int = 0
    var totalWatchSeconds: Double = 0
    var averageCompletion: Double? = nil
    var peakPeriodLabel: String = "—"

    var completionText: String {
        guard let avg = averageCompletion else { return "—" }
        return "\(Int((avg * 100).rounded()))%"
    }

    var watchTimeText: String {
        guard totalWatchSeconds >= 60 else {
            return totalWatchSeconds > 0 ? "<1 分钟" : "—"
        }
        let minutes = totalWatchSeconds / 60.0
        if minutes >= 60 {
            return String(format: "%.1f 小时", minutes / 60.0)
        }
        return "\(Int(minutes.rounded())) 分钟"
    }

    static func summarize(
        events: [WatchEvent],
        now: TimeInterval = Date().timeIntervalSince1970,
        calendar: Calendar = .current
    ) -> WatchStats {
        guard !events.isEmpty else { return WatchStats() }
        let weekCutoff = now - 7 * 86_400
        let monthCutoff = now - 30 * 86_400
        var last7 = 0
        var last30 = 0
        var totalCount = 0
        var totalSec = 0.0
        var completionSum = 0.0
        var completionCount = 0
        // 0: 深夜(0-5), 1: 上午(6-11), 2: 下午(12-17), 3: 晚间(18-23)
        var buckets = [0, 0, 0, 0]

        for event in events {
            let reps = max(1, event.watchCount ?? 1)
            totalCount += reps
            if let sec = event.effectiveWatchSeconds, sec > 0 { totalSec += sec }
            if event.time >= weekCutoff { last7 += reps }
            if event.time >= monthCutoff {
                last30 += reps
                if let w = event.watched, w.isFinite {
                    completionSum += min(1, max(0, w))
                    completionCount += 1
                }
                let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: event.time))
                let bucket = min(3, max(0, hour / 6))
                buckets[bucket] += reps
            }
        }

        let labels = ["深夜", "上午", "下午", "晚间"]
        let maxBucket = buckets.enumerated().max(by: { $0.element < $1.element })
        let peakLabel = (maxBucket?.element ?? 0) > 0 ? labels[maxBucket!.offset] : "—"

        return WatchStats(
            last7DaysCount: last7,
            last30DaysCount: last30,
            totalWatchCount: totalCount,
            totalWatchSeconds: totalSec,
            averageCompletion: completionCount > 0 ? completionSum / Double(completionCount) : nil,
            peakPeriodLabel: peakLabel)
    }
}
