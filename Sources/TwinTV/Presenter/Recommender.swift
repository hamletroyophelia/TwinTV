import Foundation

// 推荐调节的混排引擎：按 RecConfig 选出若干“来源”（排行榜分区、搜索词、某个视频的相关推荐），
// 每页从各来源轮流取，去重、去掉看过的，再按强度和官方推荐流穿插。两个平台共用。

/// 一个内容来源。`fetch(page)` 从 1 开始翻页，返回空表示用完。
struct RecSource: Sendable {
    let label: String
    var singlePage = false
    let fetch: @Sendable (_ page: Int) async -> [VideoCardItem]
}

actor FeedMixer {
    private struct Slot {
        let source: RecSource
        var page = 1
        var buffer: [VideoCardItem] = []
        var dead = false
    }

    private var slots: [Slot]
    private var cursor = 0
    private var seen: Set<String>
    private var counter = 0
    /// 这些作者的视频不要（破除茧房时是常看的作者）。
    private let dropAuthors: Set<String>
    /// 每页最多同时请求几个来源。
    private static let window = 4

    init(sources: [RecSource], exclude: Set<String> = [], dropAuthors: Set<String> = []) {
        slots = sources.map { Slot(source: $0) }
        seen = exclude
        self.dropAuthors = dropAuthors
    }

    var exhausted: Bool { slots.allSatisfy { $0.dead && $0.buffer.isEmpty } }

    private static func key(_ item: VideoCardItem) -> String {
        switch item.target {
        case .video(let bvid): bvid
        case .youtube(let id): id
        default: item.id
        }
    }

    /// 从各来源轮流取 `count` 张。
    func take(_ count: Int) async -> [VideoCardItem] {
        var out: [VideoCardItem] = []
        var rounds = 0
        while out.count < count, !exhausted, rounds < 4 {
            rounds += 1
            // 这一轮用到的来源：从 cursor 起的几个还活着的。
            var picked: [Int] = []
            var i = 0
            while picked.count < Self.window, i < slots.count {
                let index = (cursor + i) % slots.count
                if !(slots[index].dead && slots[index].buffer.isEmpty) { picked.append(index) }
                i += 1
            }
            guard !picked.isEmpty else { break }
            cursor = (cursor + 1) % max(1, slots.count)

            // 缓冲空了的并发补一页。
            let need = picked.filter { slots[$0].buffer.isEmpty && !slots[$0].dead }
            if !need.isEmpty {
                let jobs = need.map { ($0, slots[$0].source, slots[$0].page) }
                let results = await withTaskGroup(of: (Int, [VideoCardItem]).self) { group in
                    for (index, source, page) in jobs { group.addTask { (index, await source.fetch(page)) } }
                    var collected: [(Int, [VideoCardItem])] = []
                    for await result in group { collected.append(result) }
                    return collected
                }
                for (index, items) in results {
                    slots[index].page += 1
                    slots[index].buffer = items
                    if items.isEmpty || slots[index].source.singlePage { slots[index].dead = true }
                }
            }

            // 轮流各取一张，直到够数或这几个来源都空了。
            var progressed = true
            while out.count < count, progressed {
                progressed = false
                for index in picked where out.count < count {
                    while !slots[index].buffer.isEmpty {
                        var item = slots[index].buffer.removeFirst()
                        guard !item.isAd, seen.insert(Self.key(item)).inserted else { continue }
                        if !item.authorName.isEmpty, dropAuthors.contains(item.authorName) { continue }
                        counter += 1
                        item.id = "rec-\(counter)-\(Self.key(item))"
                        if item.reason.isEmpty { item.reason = slots[index].source.label }
                        out.append(item)
                        progressed = true
                        break
                    }
                }
            }
        }
        return out
    }

    /// 一页：`strength`% 来自所选方式，其余是官方推荐，均匀穿插。
    func page(official: [VideoCardItem], strength: Int, size: Int) async -> [VideoCardItem] {
        let officialKept = official.filter { item in
            guard seen.insert(Self.key(item)).inserted else { return false }
            return item.authorName.isEmpty || !dropAuthors.contains(item.authorName)
        }
        let wanted = official.isEmpty ? size : max(1, size * strength / 100)
        let custom = await take(wanted)
        let rest = Array(officialKept.prefix(max(0, size - custom.count)))
        guard !custom.isEmpty else { return rest }
        guard !rest.isEmpty else { return custom }
        // 均匀穿插（按比例走格子）。
        var out: [VideoCardItem] = []
        let total = custom.count + rest.count
        var c = 0, r = 0
        for i in 0..<total {
            let customDue = (i + 1) * custom.count / total
            if c < customDue, c < custom.count {
                out.append(custom[c]); c += 1
            } else if r < rest.count {
                out.append(rest[r]); r += 1
            } else if c < custom.count {
                out.append(custom[c]); c += 1
            }
        }
        return out
    }
}

/// 每次刷新（第 1 页）换一个新的混排器。
actor MixerBox {
    private(set) var mixer: FeedMixer?
    func set(_ m: FeedMixer?) { mixer = m }
}

// MARK: - 哔哩哔哩

enum BiliRecPlan {
    static func rank(_ zone: RankZone, label: String) -> RecSource {
        RecSource(label: label, singlePage: true) { _ in
            let list = (try? await BiliAPI.getHotsRank(rid: zone.rawValue)) ?? []
            // 排行榜是固定顺序；打乱后每次刷新看到的不一样。
            return list.shuffled().enumerated().map { VideoCardItem(hots: $0.element, index: $0.offset) }.map {
                var item = $0
                item.reason = ""
                return item
            }
        }
    }

    static func search(_ keyword: String, order: BiliAPI.SearchOrder = .totalrank, label: String) -> RecSource {
        RecSource(label: label) { page in
            guard page <= 5 else { return [] }
            let result = try? await BiliAPI.search(keyword: keyword, type: "video", page: page, order: order)
            return (result?.result ?? []).enumerated().map { VideoCardItem(search: $0.element, index: page * 1000 + $0.offset) }
        }
    }

    static func related(_ bvid: String, label: String) -> RecSource {
        RecSource(label: label, singlePage: true) { _ in
            let all = try? await BiliAPI.getVideoDetailAll(bvid: bvid)
            return (all?.related ?? []).enumerated().map {
                var item = VideoCardItem(related: $0.element, index: $0.offset)
                item.durationSeconds = $0.element.duration
                item.authorName = $0.element.owner.name
                return item
            }
        }
    }

    /// 直接拉取常看 UP 主的最新投稿（有 mid 时直走空间投稿接口，缺 mid 时降级为按 UP 主名搜索最新）。
    static func creator(mid: UInt64, name: String, label: String) -> RecSource {
        RecSource(label: label, singlePage: true) { _ in
            let page = try? await BiliAPI.getSpaceArchives(mid: mid, order: .pubdate, ps: 16)
            return (page?.items ?? []).filter { !$0.bvid.isEmpty }.enumerated().map {
                var item = VideoCardItem(space: $0.element, index: $0.offset)
                item.authorName = name.isEmpty ? $0.element.author : name
                item.durationSeconds = $0.element.duration
                item.viewCountRaw = $0.element.play
                item.danmakuCountRaw = $0.element.danmaku
                item.pubdate = $0.element.ctime
                return item
            }
        }
    }

    private static func creatorSources(
        for profile: InterestProfile,
        boosted: [String],
        prefix: String,
        limit: Int
    ) -> [RecSource] {
        var out: [RecSource] = []
        var added = Set<String>()
        let affinityByName = Dictionary(uniqueKeysWithValues: profile.creatorAffinities.map { ($0.name, $0) })

        func appendCreator(name: String, authorID: String, tag: String) {
            guard !name.isEmpty, added.insert(name).inserted else { return }
            if let mid = UInt64(authorID), mid > 0 {
                out.append(creator(mid: mid, name: name, label: "\(tag) · \(name)"))
            } else {
                out.append(search(name, order: .pubdate, label: "\(tag) · \(name)"))
            }
        }

        // 1. 优先拉取用户主动星标的博主
        for name in boosted {
            appendCreator(name: name, authorID: affinityByName[name]?.authorID ?? "", tag: "星标 UP")
            if out.count >= limit { return out }
        }
        // 2. 按综合亲和度拉取常看 UP 主（自动过滤频繁点开即关的低完播博主）
        for affinity in profile.creatorAffinities {
            if let avg = affinity.avgCompletion, avg < 0.25, affinity.watchCount >= 2 { continue }
            appendCreator(name: affinity.name, authorID: affinity.authorID, tag: prefix)
            if out.count >= limit { break }
        }
        return out
    }

    /// 画像 → 来源：常看 UP 主最新投稿、看过的视频的相关推荐、常看的标签与分区的搜索、对应的排行榜分区。
    private static func sources(for profile: InterestProfile, boosted: [String], relatedLabel: String, prefix: String) -> [RecSource] {
        var out: [RecSource] = []
        let seeds = Array(profile.videoIDs.prefix(8))
        let categories = profile.categories.prefix(3).map(\.name)
        // 标签里去掉和分区重名的、太泛的。
        let tags = profile.tags.filter { $0.count >= 2 && !categories.contains($0.name) }.prefix(4).map(\.name)
        let zones = RankZone.allCases.filter { zone in zone != .all && categories.contains { $0.contains(zone.title) || zone.title.contains($0) } }

        // 交替排列，常看 UP 主新作与相关推荐优先出现在前几页。
        var creators = creatorSources(for: profile, boosted: boosted, prefix: "\(prefix) UP", limit: 5)
        var related = seeds.map { self.related($0, label: relatedLabel) }
        var searches = (categories + tags).map { search($0, label: "\(prefix) · \($0)") }
        var ranks = zones.map { rank($0, label: "\(prefix) · \($0.title)") }
        while !creators.isEmpty || !related.isEmpty || !searches.isEmpty || !ranks.isEmpty {
            if !creators.isEmpty { out.append(creators.removeFirst()) }
            if !related.isEmpty { out.append(related.removeFirst()) }
            if !searches.isEmpty { out.append(searches.removeFirst()) }
            if !ranks.isEmpty { out.append(ranks.removeFirst()) }
        }
        return out
    }

    /// 按设置建混排器；官方推荐（或画像为空、没有来源）时返回 nil。
    static func mixer(_ config: RecConfig) -> FeedMixer? {
        let store = InterestStore.shared
        let watched = Set(store.profile(.bilibili).videoIDs)
        let boosted = CreatorPreferenceStore.shared.boostedAuthors(.bilibili)
        switch config.mode {
        case .official:
            return nil
        case .profile:
            let sources = sources(for: store.currentProfile(.bilibili), boosted: boosted, relatedLabel: "看过的视频相关", prefix: "常看")
            return sources.isEmpty ? nil : FeedMixer(sources: sources, exclude: watched)
        case .creators:
            let profile = store.currentProfile(.bilibili)
            var creators = creatorSources(for: profile, boosted: boosted, prefix: "常看 UP", limit: 8)
            var related = profile.videoIDs.prefix(4).map { self.related($0, label: "常看博主相似推荐") }
            var out: [RecSource] = []
            while !creators.isEmpty || !related.isEmpty {
                if !creators.isEmpty { out.append(creators.removeFirst()) }
                if !creators.isEmpty { out.append(creators.removeFirst()) }
                if !related.isEmpty { out.append(related.removeFirst()) }
            }
            return out.isEmpty ? nil : FeedMixer(sources: out, exclude: watched)
        case .period:
            let key = config.period.isEmpty ? (store.periods(.bilibili).last?.key ?? "") : config.period
            let sources = sources(for: store.profile(.bilibili, period: key), boosted: [], relatedLabel: "那时看过的相关", prefix: "那时常看")
            return sources.isEmpty ? nil : FeedMixer(sources: sources, exclude: watched)
        case .preset:
            let preset = RecPreset.named(config.preset)
            let label = "预设 · \(preset.name)"
            var sources = preset.biliZones.compactMap { RankZone(rawValue: $0) }.map { rank($0, label: label) }
            for (i, keyword) in preset.biliKeywords.shuffled().enumerated() {
                // 综合排序与最多播放交替，既有新内容也有经典。
                sources.append(search(keyword, order: i % 2 == 0 ? .totalrank : .click, label: label))
            }
            return FeedMixer(sources: sources, exclude: watched)
        case .explore:
            let profile = store.currentProfile(.bilibili)
            let top = profile.categories.prefix(4).map(\.name)
            // 没怎么看过的分区，每次刷新随机挑几个。
            let fresh = RankZone.allCases.filter { zone in
                zone != .all && !top.contains { $0.contains(zone.title) || zone.title.contains($0) }
            }.shuffled().prefix(5)
            var sources = fresh.map { rank($0, label: "探索 · \($0.title)") }
            let presets = RecPreset.all.filter { preset in !top.contains { $0.contains(preset.name) } }.shuffled().prefix(3)
            for preset in presets {
                if let keyword = preset.biliKeywords.randomElement() {
                    sources.append(search(keyword, order: .click, label: "探索 · \(preset.name)"))
                }
            }
            // 常看的作者（看过 3 次以上的前 20 个）暂时不出现。
            let familiar = Set(profile.authors.filter { $0.count >= 3 }.prefix(20).map(\.name))
            return FeedMixer(sources: sources.shuffled(), exclude: watched, dropAuthors: familiar)
        }
    }
}

// MARK: - YouTube

enum YouTubeRecPlan {
    static func search(_ query: String, label: String) -> RecSource {
        let box = TokenBox()
        return RecSource(label: label) { page in
            guard page <= 4 else { return [] }
            let token = await box.token
            if page > 1, token == nil { return [] }
            let result = try? await YouTubeAPI.search(query, continuation: page == 1 ? nil : token)
            await box.set(result?.continuation)
            return (result?.videos ?? []).filter { !$0.isLive }.map { VideoCardItem(youtube: $0) }
        }
    }

    static func related(_ videoID: String, label: String) -> RecSource {
        RecSource(label: label, singlePage: true) { _ in
            let info = try? await YouTubeAPI.watchInfo(videoID)
            return (info?.related ?? []).filter { !$0.isLive }.prefix(14).map { VideoCardItem(youtube: $0) }
        }
    }

    /// 直接拉取常看 YouTube 频道的最新投稿（有 channelID 时直走 browse 接口，缺 ID 时降级搜索）。
    static func creator(channelID: String, name: String, label: String) -> RecSource {
        RecSource(label: label, singlePage: true) { _ in
            let page = try? await YouTubeAPI.browse(channelID, params: YouTubeAPI.channelVideosParams)
            return (page?.videos ?? []).filter { !$0.isLive }.prefix(14).map {
                var item = VideoCardItem(youtube: $0)
                if item.authorName.isEmpty { item.authorName = name }
                return item
            }
        }
    }

    /// 破除茧房时随机取的话题（尽量分散）。
    static let exploreQueries = [
        "documentary", "science explained", "history documentary", "cooking", "street food", "travel vlog", "architecture",
        "woodworking", "classical music", "jazz live", "nature wildlife", "space exploration", "math explained",
        "philosophy lecture", "art history", "design process", "urban planning", "chess", "board games", "hiking",
        "car review", "restoration", "language learning", "economics explained", "short film", "stand up comedy",
        "sports highlights", "indie game", "photography tutorial", "gardening",
    ]

    private static func creatorSources(
        for profile: InterestProfile,
        boosted: [String],
        prefix: String,
        limit: Int
    ) -> [RecSource] {
        var out: [RecSource] = []
        var added = Set<String>()
        let affinityByName = Dictionary(uniqueKeysWithValues: profile.creatorAffinities.map { ($0.name, $0) })

        func appendCreator(name: String, channelID: String, tag: String) {
            guard !name.isEmpty, added.insert(name).inserted else { return }
            if !channelID.isEmpty {
                out.append(creator(channelID: channelID, name: name, label: "\(tag) · \(name)"))
            } else {
                out.append(search(name, label: "\(tag) · \(name)"))
            }
        }

        for name in boosted {
            appendCreator(name: name, channelID: affinityByName[name]?.authorID ?? "", tag: "星标频道")
            if out.count >= limit { return out }
        }
        for affinity in profile.creatorAffinities {
            if let avg = affinity.avgCompletion, avg < 0.25, affinity.watchCount >= 2 { continue }
            appendCreator(name: affinity.name, channelID: affinity.authorID, tag: prefix)
            if out.count >= limit { break }
        }
        return out
    }

    private static func sources(for profile: InterestProfile, boosted: [String], relatedLabel: String, prefix: String) -> [RecSource] {
        var out: [RecSource] = []
        var related = profile.videoIDs.prefix(10).map { self.related($0, label: relatedLabel) }
        var channels = creatorSources(for: profile, boosted: boosted, prefix: prefix, limit: 5)
        while !related.isEmpty || !channels.isEmpty {
            if !channels.isEmpty { out.append(channels.removeFirst()) }
            if !related.isEmpty { out.append(related.removeFirst()) }
            if !related.isEmpty { out.append(related.removeFirst()) }
        }
        return out
    }

    @MainActor static func mixer(_ config: RecConfig) -> FeedMixer? {
        let store = InterestStore.shared
        let watched = Set(store.profile(.youtube).videoIDs).union(YouTubeWatchHistory.ids)
        let boosted = CreatorPreferenceStore.shared.boostedAuthors(.youtube)
        switch config.mode {
        case .official:
            return nil
        case .profile:
            var profile = store.currentProfile(.youtube)
            // 画像功能加入之前看过的视频（只有编号）也算种子。
            if profile.videoIDs.count < 5 {
                profile.videoIDs += YouTubeWatchHistory.ids.filter { !profile.videoIDs.contains($0) }
            }
            let sources = sources(for: profile, boosted: boosted, relatedLabel: "看过的视频相关", prefix: "常看")
            return sources.isEmpty ? nil : FeedMixer(sources: sources, exclude: watched)
        case .creators:
            let profile = store.currentProfile(.youtube)
            var channels = creatorSources(for: profile, boosted: boosted, prefix: "常看频道", limit: 8)
            var related = profile.videoIDs.prefix(4).map { self.related($0, label: "常看博主相似推荐") }
            var out: [RecSource] = []
            while !channels.isEmpty || !related.isEmpty {
                if !channels.isEmpty { out.append(channels.removeFirst()) }
                if !channels.isEmpty { out.append(channels.removeFirst()) }
                if !related.isEmpty { out.append(related.removeFirst()) }
            }
            return out.isEmpty ? nil : FeedMixer(sources: out, exclude: watched)
        case .period:
            let key = config.period.isEmpty ? (store.periods(.youtube).last?.key ?? "") : config.period
            let sources = sources(for: store.profile(.youtube, period: key), boosted: [], relatedLabel: "那时看过的相关", prefix: "那时常看")
            return sources.isEmpty ? nil : FeedMixer(sources: sources, exclude: watched)
        case .preset:
            let preset = RecPreset.named(config.preset)
            let sources = preset.youtubeQueries.shuffled().map { search($0, label: "预设 · \(preset.name)") }
            return FeedMixer(sources: sources, exclude: watched)
        case .explore:
            let profile = store.currentProfile(.youtube)
            let sources = exploreQueries.shuffled().prefix(6).map { search($0, label: "探索 · \($0)") }
            let familiar = Set(profile.authors.filter { $0.count >= 3 }.prefix(20).map(\.name))
            return FeedMixer(sources: Array(sources), exclude: watched, dropAuthors: familiar)
        }
    }
}

private actor TokenBox {
    var token: String?
    func set(_ t: String?) { token = t }
}

// MARK: - 推荐流的后处理（官方推荐与混排都经过这里）

/// “不感兴趣”的记录（卡片右键）。只存在本机，用来在之后的推荐里少出现相似内容。
final class RecFeedback: @unchecked Sendable {
    static let shared = RecFeedback(identities: .shared)
    private let identities: RecommendationIdentities
    private let defaults: UserDefaults

    struct Entry: Codable, Sendable {
        var platform: RecPlatform
        var id: String
        var author: String
        var title: String
        var time: Double
        var identity: String? = nil
    }

    private static let key = "recommend.feedback"
    private static let limit = 600
    private let lock = NSLock()
    private var entries: [Entry]

    init(defaults: UserDefaults = .standard, identities: RecommendationIdentities = .init()) {
        self.identities = identities
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
            let list = try? JSONDecoder().decode([Entry].self, from: data)
        {
            entries = list
        } else {
            entries = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }

    func dislike(_ item: VideoCardItem, platform: RecPlatform) {
        lock.lock()
        let identity = identities.scope(platform)
        entries.removeAll { $0.platform == platform && $0.identity == identity && $0.id == RecTuning.key(item) }
        entries.append(
            Entry(platform: platform, id: RecTuning.key(item), author: item.authorName, title: item.title, time: Date().timeIntervalSince1970, identity: identity))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        save()
        lock.unlock()
        NotificationCenter.default.post(name: InterestStore.didChange, object: nil)
    }

    func count(_ platform: RecPlatform) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let identity = identities.scope(platform)
        return entries.filter { $0.platform == platform && $0.identity == identity }.count
    }

    func clear(_ platform: RecPlatform, scope: String? = nil) {
        lock.lock()
        let identity = scope ?? identities.scope(platform)
        entries.removeAll { $0.platform == platform && $0.identity == identity }
        save()
        lock.unlock()
    }

    /// 给过滤用的快照：点过的视频、作者被点的次数、标题的二元组集合。
    func snapshot(_ platform: RecPlatform) -> (ids: Set<String>, authors: [String: Int], titles: [Set<String>]) {
        lock.lock()
        let identity = identities.scope(platform)
        let list = entries.filter { $0.platform == platform && $0.identity == identity }
        lock.unlock()
        var authors: [String: Int] = [:]
        for entry in list where !entry.author.isEmpty { authors[entry.author, default: 0] += 1 }
        // 标题相似度只看最近的 120 条，避免每页都和几百个标题比。
        return (Set(list.map(\.id)), authors, list.suffix(120).map { RecTuning.bigrams($0.title) })
    }
}

/// B 站本地推荐重排的时长偏好。
enum RecDurationPreference: String, CaseIterable, Identifiable, Sendable {
    case any
    case medium
    case long

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: "不限"
        case .medium: "中视频"
        case .long: "长视频"
        }
    }

    var caption: String {
        switch self {
        case .any: "不按时长加权"
        case .medium: "优先 3–20 分钟"
        case .long: "优先 10 分钟以上"
        }
    }
}

/// 双平台统一的本地推荐重排器（保留 `BiliFeedRanker` 名称兼容现有调用与测试）。
typealias UnifiedFeedRanker = BiliFeedRanker

/// 双平台推荐流本地多因子重排器：整合服务端原始位次、博主亲和度（观看时长 + 观看/复看次数 + 完播率）、
/// 兴趣关键词、互动质量（赞/币/藏/弹幕密度/播放基线）、时长偏好与自适应时长匹配、新鲜度及标题党降权。
enum BiliFeedRanker {
    struct Config: Equatable, Sendable {
        var smartRank: Bool = true
        var antiClickbait: Bool = true
        var durationPreference: RecDurationPreference = .any
        /// 观看时长权重（0.0–2.0，默认 1.0）。
        var watchTimeWeight: Double = 1.0
        /// 观看/复看次数权重（0.0–2.0，默认 1.0）。
        var watchCountWeight: Double = 1.0

        static var current: Config {
            let d = UserDefaults.standard
            let timeW = d.object(forKey: RecTuning.watchTimeWeightKey) as? Double ?? 1.0
            let countW = d.object(forKey: RecTuning.watchCountWeightKey) as? Double ?? 1.0
            return Config(
                smartRank: d.bool(forKey: RecTuning.smartRankKey),
                antiClickbait: d.bool(forKey: RecTuning.antiClickbaitKey),
                durationPreference: RecDurationPreference(rawValue: d.string(forKey: RecTuning.durationPrefKey) ?? "") ?? .any,
                watchTimeWeight: min(2.0, max(0.0, timeW)),
                watchCountWeight: min(2.0, max(0.0, countW)))
        }
    }

    private static let clickbaitPatterns = [
        "震惊", "千万别", "不看后悔", "速看", "建议收藏", "全网最全", "疯传", "曝光！", "竟然", "终于有人说清",
    ]
    private static let qualityReasonPatterns = [
        "百万播放", "点赞飙升", "高赞", "已关注", "万点赞", "热门",
    ]

    /// 单页重排共享的预计算索引：把博主亲和度、作者频次与小写兴趣词从每条 O(M) 扫描降为 O(1) 查表。
    private struct ScoringContext {
        let profileIsEmpty: Bool
        let averageWatchSeconds: Double?
        let affinityByName: [String: InterestProfile.CreatorAffinity]
        let maxAffinityScore: Double
        let authorCountByName: [String: Int]
        let maxAuthorCount: Int
        let lowercasedTerms: [(term: String, weight: Double)]
        let maxTermWeight: Double

        init(profile: InterestProfile) {
            self.profileIsEmpty = profile.isEmpty
            self.averageWatchSeconds = profile.averageWatchSeconds
            if profile.isEmpty {
                self.affinityByName = [:]
                self.maxAffinityScore = 1.0
                self.authorCountByName = [:]
                self.maxAuthorCount = 1
                self.lowercasedTerms = []
                self.maxTermWeight = 1.0
                return
            }
            var affMap: [String: InterestProfile.CreatorAffinity] = [:]
            affMap.reserveCapacity(profile.creatorAffinities.count)
            for affinity in profile.creatorAffinities where affMap[affinity.name] == nil {
                affMap[affinity.name] = affinity
            }
            self.affinityByName = affMap
            self.maxAffinityScore = max(0.001, profile.creatorAffinities.first?.score ?? 1.0)

            var authMap: [String: Int] = [:]
            authMap.reserveCapacity(profile.authors.count)
            for author in profile.authors where authMap[author.name] == nil {
                authMap[author.name] = author.count
            }
            self.authorCountByName = authMap
            self.maxAuthorCount = max(1, profile.authors.first?.count ?? 1)

            let rawTerms = (profile.tags.prefix(12) + profile.categories.prefix(5)).filter { $0.name.count >= 2 }
            let terms = rawTerms.map { term -> (term: String, weight: Double) in
                (term.name.lowercased(), term.score > 0 ? term.score : Double(term.count))
            }
            self.lowercasedTerms = terms
            self.maxTermWeight = max(0.001, terms.map(\.weight).max() ?? 1.0)
        }
    }

    /// 计算单条视频卡片的综合本地得分（越高越靠前），双平台通用。
    static func score(
        _ item: VideoCardItem,
        originalIndex: Int,
        totalCount: Int,
        profile: InterestProfile,
        config: Config,
        boostedAuthors: Set<String> = [],
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Double {
        score(
            item,
            originalIndex: originalIndex,
            totalCount: totalCount,
            context: ScoringContext(profile: profile),
            config: config,
            boostedAuthors: boostedAuthors,
            now: now
        )
    }

    private static func score(
        _ item: VideoCardItem,
        originalIndex: Int,
        totalCount: Int,
        context: ScoringContext,
        config: Config,
        boostedAuthors: Set<String>,
        now: TimeInterval
    ) -> Double {
        let count = max(1, totalCount)
        // 1. 保留服务端 / 混排原始位次信号（线性衰减 1.2 -> 0.0）
        var total = (1.0 - Double(originalIndex) / Double(count)) * 1.2

        // 2. 博主亲和度与兴趣画像匹配（星标博主 + 完播/复看加权的常看博主 + 标题命中常用标签/分区）
        var isFavoredCreator = false
        if !item.authorName.isEmpty, boostedAuthors.contains(item.authorName) {
            total += 1.10
            isFavoredCreator = true
        }
        if !context.profileIsEmpty {
            if !item.authorName.isEmpty {
                if let affinity = context.affinityByName[item.authorName] {
                    total += 0.80 * min(1.0, affinity.score / context.maxAffinityScore)
                    // 累计观看时长加权（按对数平滑，避免单一超长视频垄断）
                    if affinity.totalWatchSeconds > 0, config.watchTimeWeight > 0 {
                        total += min(0.45, log1p(affinity.totalWatchSeconds / 300.0) * 0.20) * config.watchTimeWeight
                    }
                    // 观看/复看次数加权（高频复看博主稳定靠前）
                    if affinity.watchCount >= 2, config.watchCountWeight > 0 {
                        total += min(0.40, log1p(Double(affinity.watchCount - 1)) * 0.18) * config.watchCountWeight
                    }
                    if let avg = affinity.avgCompletion {
                        if avg >= 0.70 {
                            total += 0.20
                            isFavoredCreator = true
                        } else if avg < 0.20, affinity.watchCount >= 2 {
                            // 频繁点开几秒就关的博主自动降权，避免误判为喜欢。
                            total -= 0.35
                        }
                    } else if affinity.watchCount >= 2 {
                        isFavoredCreator = true
                    }
                } else if let authorCount = context.authorCountByName[item.authorName] {
                    total += 0.55 * (Double(authorCount) / Double(context.maxAuthorCount))
                    isFavoredCreator = true
                }
            }
            if !context.lowercasedTerms.isEmpty {
                let lowerTitle = item.title.lowercased()
                var keywordScore = 0.0
                for entry in context.lowercasedTerms where lowerTitle.contains(entry.term) {
                    keywordScore += 0.22 * min(1, entry.weight / context.maxTermWeight)
                    if keywordScore >= 0.66 { keywordScore = 0.66; break }
                }
                total += keywordScore
            }
        }

        // 3. 互动质量（点赞 / 投币 / 收藏比率 + 弹幕密度 + 官方高质量推荐标签）
        // 比率而不是绝对数，避免百万播放把排序抬满。投币、收藏比点赞更稀缺，权重更高。
        if let viewCount = item.viewCountRaw, viewCount > 0 {
            let views = Double(viewCount)
            if let like = item.likeCount {
                total += min(0.28, Double(like) / views * 4.0)
            }
            if let coin = item.coinCount {
                total += min(0.36, Double(coin) / views * 18.0)
            }
            if let favorite = item.favoriteCount {
                total += min(0.42, Double(favorite) / views * 12.0)
            }
            if let danmaku = item.danmakuCountRaw {
                let density = Double(danmaku) / max(views, 500)
                // B 站正常优质视频弹幕率一般在 0.2%–1.5% 之间，上限 0.35 避免异常刷弹幕主导。
                total += min(0.35, density * 35.0)
            }
        }
        if !item.reason.isEmpty, qualityReasonPatterns.contains(where: { item.reason.contains($0) }) {
            total += 0.22
        }

        // 4. 时长偏好（显式偏好 + 从历史观看时长自动学习的自适应时长匹配）
        if let sec = item.durationSeconds, sec > 0 {
            switch config.durationPreference {
            case .any:
                if config.antiClickbait, sec < 30 { total -= 0.18 }
                if let avgSec = context.averageWatchSeconds, avgSec >= 60, config.watchTimeWeight > 0 {
                    let ratio = Double(sec) / avgSec
                    if ratio >= 0.5 && ratio <= 2.2 {
                        total += 0.16 * min(1.5, config.watchTimeWeight)
                    }
                }
            case .medium:
                if (180...1200).contains(sec) {
                    total += 0.35
                } else if sec < 45 {
                    total -= 0.35
                }
            case .long:
                if sec >= 600 {
                    total += 0.45
                } else if sec < 120 {
                    total -= 0.45
                }
            }
        }

        // 5. 新鲜度加权（常看/星标博主 7 天内新作额外加权）
        if let pub = item.pubdate, pub > 0 {
            let ageDays = max(0, (now - Double(pub)) / 86_400)
            if ageDays <= 3 {
                total += 0.18
            } else if ageDays <= 14 {
                total += 0.08
            }
            if isFavoredCreator, ageDays <= 7 {
                total += 0.25
            }
        }

        // 6. 标题党 / 营销号降权
        if config.antiClickbait {
            var hits = 0
            for pattern in clickbaitPatterns where item.title.contains(pattern) {
                hits += 1
            }
            total -= min(1.1, Double(hits) * 0.55)
            let exclamations = item.title.filter { $0 == "!" || $0 == "！" || $0 == "?" || $0 == "？" }.count
            if exclamations >= 3 { total -= 0.25 }
        }

        return total
    }

    /// 对视频卡片重排（同时支持 B 站与 YouTube）；非视频卡片（直播、番剧、广告）保持原位不动。
    static func rerank(
        _ items: [VideoCardItem],
        profile: InterestProfile,
        config: Config,
        boostedAuthors: Set<String> = [],
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [VideoCardItem] {
        guard config.smartRank, items.count >= 2 else { return items }
        let context = ScoringContext(profile: profile)
        var videoSlots: [Int] = []
        var scored: [(item: VideoCardItem, score: Double, index: Int)] = []
        videoSlots.reserveCapacity(items.count)
        scored.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            let isRankableVideo: Bool
            switch item.target {
            case .video, .youtube: isRankableVideo = !item.isAd
            default: isRankableVideo = false
            }
            guard isRankableVideo else { continue }
            videoSlots.append(i)
            scored.append((
                item,
                score(item, originalIndex: i, totalCount: items.count, context: context, config: config, boostedAuthors: boostedAuthors, now: now),
                i
            ))
        }
        guard scored.count >= 2 else { return items }
        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }
        var out = items
        for (slotIndex, entry) in zip(videoSlots, scored) {
            out[slotIndex] = entry.item
        }
        return out
    }
}

/// 推荐流的后处理：负反馈过滤 → 去掉看过的 → B 站智能重排 → 打散相同作者。各项可在“设置 / 推荐调节”里开关。
enum RecTuning {
    static let diversityKey = "recommend.diversity"
    static let freshKey = "recommend.hideWatched"
    static let feedbackKey = "recommend.learnFeedback"
    static let smartRankKey = "recommend.smartRank"
    static let antiClickbaitKey = "recommend.antiClickbait"
    static let durationPrefKey = "recommend.durationPref"
    static let watchTimeWeightKey = "recommend.watchTimeWeight"
    static let watchCountWeightKey = "recommend.watchCountWeight"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            diversityKey: true,
            freshKey: true,
            feedbackKey: true,
            smartRankKey: true,
            antiClickbaitKey: true,
            durationPrefKey: RecDurationPreference.any.rawValue,
            watchTimeWeightKey: 1.0,
            watchCountWeightKey: 1.0,
        ])
    }

    static func key(_ item: VideoCardItem) -> String {
        switch item.target {
        case .video(let bvid): bvid
        case .youtube(let id): id
        default: item.id
        }
    }

    /// 标题的字符二元组（去掉空白与标点、不分大小写），用来算两个标题有多像。
    static func bigrams(_ title: String) -> Set<String> {
        let chars = Array(title.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        guard chars.count >= 2 else { return [] }
        var out = Set<String>()
        for i in 0..<(chars.count - 1) { out.insert(String(String.UnicodeScalarView([chars[i], chars[i + 1]]))) }
        return out
    }

    static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let common = a.intersection(b).count
        return Double(common) / Double(a.count + b.count - common)
    }

    /// 可继续翻页的推荐流限制同作者占比。公开频道仅有一批近期内容，交错显示但保留全部。
    static func diversify(_ items: [VideoCardItem], cap: Int? = 3) -> [VideoCardItem] {
        if cap == nil {
            var order: [String] = []
            var channels: [String: [VideoCardItem]] = [:]
            for item in items {
                let id = item.channelID.isEmpty ? item.authorName : item.channelID
                if channels[id] == nil { order.append(id) }
                channels[id, default: []].append(item)
            }
            var output: [VideoCardItem] = []
            var index = 0
            while !order.isEmpty {
                order = order.filter { id in
                    guard let group = channels[id], index < group.count else { return false }
                    output.append(group[index])
                    return index + 1 < group.count
                }
                index += 1
            }
            return output
        }
        var counts: [String: Int] = [:]
        var pool: [VideoCardItem] = []
        for item in items {
            guard !item.authorName.isEmpty else { pool.append(item); continue }
            counts[item.authorName, default: 0] += 1
            if let cap, counts[item.authorName, default: 0] > cap, items.count >= 12 { continue }
            pool.append(item)
        }
        // 贪心：每次取第一个和上一张不同作者的；实在没有就按原顺序。
        var out: [VideoCardItem] = []
        out.reserveCapacity(pool.count)
        while !pool.isEmpty {
            let last = out.last?.authorName ?? ""
            let index = last.isEmpty ? 0 : (pool.firstIndex { $0.authorName != last } ?? 0)
            out.append(pool.remove(at: index))
        }
        return out
    }

    /// 一页推荐的后处理。只动视频卡片；直播、番剧、广告卡片原样保留。
    static func refine(_ items: [VideoCardItem], platform: RecPlatform) -> [VideoCardItem] {
        let defaults = UserDefaults.standard
        var out = items
        if defaults.bool(forKey: feedbackKey) {
            let feedback = RecFeedback.shared.snapshot(platform)
            if !feedback.ids.isEmpty {
                var demoted: [VideoCardItem] = []
                out = out.filter { item in
                    guard isVideo(item) else { return true }
                    if feedback.ids.contains(key(item)) { return false }
                    let strikes = feedback.authors[item.authorName] ?? 0
                    // 同一个作者点过两次以上：不再出现；点过一次：排到这一页最后。
                    if strikes >= 2 { return false }
                    let grams = bigrams(item.title)
                    if feedback.titles.contains(where: { similarity($0, grams) >= 0.6 }) { return false }
                    if strikes == 1 {
                        demoted.append(item)
                        return false
                    }
                    return true
                }
                out += demoted
            }
        }
        if defaults.bool(forKey: freshKey) {
            let watched = Set(InterestStore.shared.profile(platform).videoIDs)
            if !watched.isEmpty { out = out.filter { !isVideo($0) || !watched.contains(key($0)) } }
        }
        if RecConfig.current(platform).mode != .explore {
            let config = BiliFeedRanker.Config.current
            if config.smartRank {
                let profile = InterestStore.shared.currentProfile(platform)
                let boosted = CreatorPreferenceStore.shared.boostedSet(platform)
                out = BiliFeedRanker.rerank(out, profile: profile, config: config, boostedAuthors: boosted)
            }
        }
        if defaults.bool(forKey: diversityKey) { out = diversify(out, cap: platform == .youtube ? nil : 3) }
        return out
    }

    private static func isVideo(_ item: VideoCardItem) -> Bool {
        switch item.target {
        case .video, .youtube: !item.isAd
        default: false
        }
    }
}
