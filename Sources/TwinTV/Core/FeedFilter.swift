import Foundation
import Synchronization

/// 推荐流里的内容过滤（两个平台共用）：短视频、短剧 / AI 短剧、自定义关键词、屏蔽的 UP。
/// 只用于推荐、热门、搜索、动态、YouTube 首页等“系统推给你的”列表；UP 空间、历史、稍后再看、收藏不过滤。
enum FeedFilter {
    static let minDurationKey = "feed.minDuration"  // 秒；0 = 不按时长过滤
    static let hideDramaKey = "feed.hideShortDrama"
    static let hideShortsKey = "feed.hideYouTubeShorts"
    static let keywordsKey = "feed.keywords"  // 每行一个；以 / 包起来的是正则，例如 /第\d+集/
    static let blockedUpsKey = "feed.blockedUps"  // 每行 “名字”
    static let countKey = "feed.filteredCount"
    static let countDateKey = "feed.filteredDate"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            minDurationKey: 0, hideDramaKey: true, hideShortsKey: true, keywordsKey: "", blockedUpsKey: "",
        ])
    }

    // MARK: 短剧 / AI 短剧识别

    /// 直接点名的类型词：出现即判为短剧。
    static let dramaWords = ["短剧", "微短剧", "漫剧", "爽剧", "AI剧", "AI短剧", "AI漫剧", "AI动态漫", "沙雕动画剧"]
    /// 常见短剧套路词：单独出现不算，和“集数 / 全集 / 大结局”同时出现，或出现两个以上才算。
    static let dramaTropes = [
        "霸总", "总裁", "战神", "赘婿", "重生", "逆袭", "闪婚", "萌宝", "神医", "龙王", "退婚", "千金", "真假千金",
        "穿越", "首富", "离婚后", "被逐出", "下山", "夫人她", "马甲",
    ]
    private static let episodeRegex = try! NSRegularExpression(
        pattern: #"(第\s*[0-9一二三四五六七八九十百]+\s*集|全\s*[0-9]+\s*集|[0-9]+\s*集全|大结局|全集|合集|一口气看完)"#)

    static func looksLikeShortDrama(_ title: String) -> Bool {
        let t = title.replacingOccurrences(of: " ", with: "")
        let upper = t.uppercased()
        if dramaWords.contains(where: { upper.contains($0.uppercased()) }) { return true }
        let tropes = dramaTropes.filter { t.contains($0) }.count
        let episodes = episodeRegex.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
        return tropes >= 2 || (tropes >= 1 && episodes)
    }

    // MARK: 判断

    struct Rules: Sendable {
        var minDuration = 0
        var hideDrama = true
        var hideShorts = true
        var keywords: [String] = []
        var regexes: [NSRegularExpression] = []
        var blockedUps: Set<String> = []

        private struct Key: Equatable {
            let minDuration: Int
            let hideDrama: Bool
            let hideShorts: Bool
            let keywordsText: String
            let blockedUpsText: String
        }

        private static let cache = Mutex<(key: Key, rules: Rules)?>(nil)

        /// 当前设置里的过滤规则。按设置原文缓存：设置没变时不重复拆分文本、编译正则。
        static func current() -> Rules {
            let d = UserDefaults.standard
            let key = Key(
                minDuration: d.integer(forKey: minDurationKey),
                hideDrama: d.bool(forKey: hideDramaKey),
                hideShorts: d.bool(forKey: hideShortsKey),
                keywordsText: d.string(forKey: keywordsKey) ?? "",
                blockedUpsText: d.string(forKey: blockedUpsKey) ?? "")
            return cache.withLock { cached in
                if let cached, cached.key == key { return cached.rules }
                var r = Rules()
                r.minDuration = key.minDuration
                r.hideDrama = key.hideDrama
                r.hideShorts = key.hideShorts
                for line in lines(key.keywordsText) {
                    if line.count > 2, line.hasPrefix("/"), line.hasSuffix("/"),
                        let re = try? NSRegularExpression(pattern: String(line.dropFirst().dropLast()), options: [.caseInsensitive])
                    {
                        r.regexes.append(re)
                    } else {
                        r.keywords.append(line.lowercased())
                    }
                }
                r.blockedUps = Set(lines(key.blockedUpsText))
                cached = (key, r)
                return r
            }
        }
    }

    static func lines(_ text: String?) -> [String] {
        (text ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func shouldHide(_ item: VideoCardItem, rules: Rules) -> Bool {
        // 只过滤视频；直播间、番剧、网页卡片不动。
        let isYouTube: Bool
        switch item.target {
        case .video: isYouTube = false
        case .youtube: isYouTube = true
        default: return false
        }
        if let seconds = item.durationSeconds, seconds > 0 {
            if rules.minDuration > 0, seconds < rules.minDuration { return true }
            if isYouTube, rules.hideShorts, seconds <= 60 { return true }
        }
        if rules.hideDrama, looksLikeShortDrama(item.title) { return true }
        let title = item.title.lowercased()
        if rules.keywords.contains(where: { title.contains($0) }) { return true }
        let range = NSRange(item.title.startIndex..., in: item.title)
        if rules.regexes.contains(where: { $0.firstMatch(in: item.title, range: range) != nil }) { return true }
        if !item.authorName.isEmpty, rules.blockedUps.contains(item.authorName) { return true }
        return false
    }

    /// 过滤一页，并累计“今天已过滤”的数量。
    static func apply(_ items: [VideoCardItem]) -> [VideoCardItem] {
        let rules = Rules.current()
        let kept = items.filter { !shouldHide($0, rules: rules) }
        let removed = items.count - kept.count
        if removed > 0 { addToTodayCount(removed) }
        return kept
    }

    static var todayCount: Int {
        let d = UserDefaults.standard
        return d.string(forKey: countDateKey) == today ? d.integer(forKey: countKey) : 0
    }

    static var today: String {
        // 本地日期（ISO 样式默认是 UTC，会在早上 8 点前算成前一天）。
        Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash))
    }

    private static func addToTodayCount(_ n: Int) {
        let d = UserDefaults.standard
        let base = todayCount
        d.set(today, forKey: countDateKey)
        d.set(base + n, forKey: countKey)
    }

    /// 把 UP 主加入屏蔽列表（卡片右键“不看这个 UP”）。
    static func blockUp(_ name: String) {
        guard !name.isEmpty else { return }
        let d = UserDefaults.standard
        var list = lines(d.string(forKey: blockedUpsKey))
        if !list.contains(name) { list.append(name) }
        d.set(list.joined(separator: "\n"), forKey: blockedUpsKey)
    }
}
