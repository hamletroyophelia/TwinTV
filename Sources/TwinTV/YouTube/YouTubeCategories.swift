import Foundation
import Observation

/// YouTube 首页的一个分类。内置分类的搜索词按内容语言取（见 YouTubeSectionView.Topic）；自定义分类用自己的关键词。
struct YouTubeCategory: Identifiable, Hashable, Codable, Sendable {
    /// “builtin:<名称>” / “custom:<uuid>” / “channel:<频道名>”（自动加入的常看频道，不存盘）。
    var id: String
    var title: String
    var icon: String
    /// 自定义分类的关键词（一个或多个，多个时结果穿插）；内置分类为空。
    var queries: [String] = []
    var hidden = false

    var isBuiltin: Bool { id.hasPrefix("builtin:") }
    var isChannel: Bool { id.hasPrefix("channel:") }
    var topic: YouTubeSectionView.Topic? { isBuiltin ? YouTubeSectionView.Topic(rawValue: String(id.dropFirst(8))) : nil }
}

/// 分类的顺序、显示 / 隐藏、自定义分类，以及按使用情况的动态调整。全部存在本机。
///
/// 动态调整有两部分，都可以关：
/// - 自动排序：常点的分类排前面。每次点分类记一次，分数按 21 天半衰期衰减；顺序只在进入首页时重算，
///   不会在眼前跳动。分数相同的保持手动顺序。
/// - 常看频道：兴趣画像里看过 3 次以上的频道自动出现在分类条末尾（最多 3 个），不再常看就自己消失。
@MainActor
@Observable
final class YouTubeCategoryStore {
    static let shared = YouTubeCategoryStore()

    static let storeKey = "youtube.categories.v2"
    static let usageKey = "youtube.categoryUsage"
    static let autoSortKey = "youtube.categoryAutoSort"
    static let autoChannelsKey = "youtube.categoryAutoChannels"
    /// 旧版的自定义分类（每行一个搜索词），第一次启动时迁移。
    private static let legacyKey = "youtube.customTopics"
    static let forYouID = "forYou"

    /// 用户排的顺序（含隐藏的）。不含“为你推荐”——它固定在最前，不能隐藏。
    private(set) var categories: [YouTubeCategory] = []
    var autoSort: Bool { didSet { UserDefaults.standard.set(autoSort, forKey: Self.autoSortKey); refreshOrder() } }
    var autoChannels: Bool {
        didSet { UserDefaults.standard.set(autoChannels, forKey: Self.autoChannelsKey); refreshOrder() }
    }
    /// 分类条实际显示的（已排序、已去掉隐藏的、已加上常看频道）。进入首页与改设置时重算。
    private(set) var visible: [YouTubeCategory] = []

    private struct Usage: Codable {
        var score: Double
        var time: Double
    }

    @ObservationIgnored private var usage: [String: Usage] = [:]
    private static let halfLifeDays = 21.0

    private static var builtins: [YouTubeCategory] {
        YouTubeSectionView.Topic.allCases.filter { $0 != .forYou }.map {
            YouTubeCategory(id: "builtin:\($0.rawValue)", title: $0.title, icon: $0.icon)
        }
    }

    private init() {
        let d = UserDefaults.standard
        autoSort = d.object(forKey: Self.autoSortKey) as? Bool ?? true
        autoChannels = d.object(forKey: Self.autoChannelsKey) as? Bool ?? true
        if let data = d.data(forKey: Self.storeKey), let list = try? JSONDecoder().decode([YouTubeCategory].self, from: data) {
            categories = list
        } else {
            categories = Self.builtins
            // 迁移旧版“固定为分类”的搜索词。
            for line in FeedFilter.lines(d.string(forKey: Self.legacyKey)) {
                categories.append(YouTubeCategory(id: "custom:\(UUID().uuidString)", title: line, icon: "pin.fill", queries: [line]))
            }
        }
        // 新版本加的内置分类补到末尾；已经不存在的内置分类去掉。
        let known = Set(Self.builtins.map(\.id))
        categories.removeAll { $0.isBuiltin && !known.contains($0.id) }
        for builtin in Self.builtins where !categories.contains(where: { $0.id == builtin.id }) { categories.append(builtin) }
        if let data = d.data(forKey: Self.usageKey), let saved = try? JSONDecoder().decode([String: Usage].self, from: data) {
            usage = saved
        }
        refreshOrder()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(categories) { UserDefaults.standard.set(data, forKey: Self.storeKey) }
        refreshOrder()
    }

    // MARK: - 动态调整

    private func score(_ id: String, now: Double) -> Double {
        guard let u = usage[id] else { return 0 }
        return u.score * pow(0.5, max(0, now - u.time) / 86400 / Self.halfLifeDays)
    }

    /// 点了一个分类：记一次使用。不立刻重排（下次进入首页时才体现）。
    func noteUse(_ id: String) {
        guard id != Self.forYouID, !id.hasPrefix("channel:") else { return }
        let now = Date().timeIntervalSince1970
        usage[id] = Usage(score: score(id, now: now) + 1, time: now)
        if let data = try? JSONEncoder().encode(usage) { UserDefaults.standard.set(data, forKey: Self.usageKey) }
    }

    /// 常看的频道（看过 3 次以上，按最近 30 天的画像，最多 `limit` 个），不含已经手动加成分类的。
    func frequentChannels(limit: Int = 3) -> [String] {
        let taken = Set(categories.flatMap { [$0.title] + $0.queries })
        return InterestStore.shared.currentProfile(.youtube).authors
            .filter { $0.count >= 3 && !taken.contains($0.name) }.prefix(limit).map(\.name)
    }

    /// 重算分类条：隐藏的去掉；开了自动排序就按使用分数排（分数差不到 0.5 的保持手动顺序，避免来回抖动）；末尾加常看频道。
    func refreshOrder() {
        var list = categories.filter { !$0.hidden }
        if autoSort {
            let now = Date().timeIntervalSince1970
            let indexed = list.enumerated().map { (offset: $0.offset, item: $0.element, score: (score($0.element.id, now: now) * 2).rounded() / 2) }
            list = indexed.sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }.map(\.item)
        }
        if autoChannels {
            list += frequentChannels().map { YouTubeCategory(id: "channel:\($0)", title: $0, icon: "person.crop.circle", queries: [$0]) }
        }
        visible = list
    }

    // MARK: - 用户调整

    func category(_ id: String) -> YouTubeCategory? {
        categories.first { $0.id == id } ?? visible.first { $0.id == id }
    }

    func setHidden(_ id: String, _ hidden: Bool) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[i].hidden = hidden
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        categories.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// 新建自定义分类；关键词为空时用名称当关键词。返回新分类的 id。
    @discardableResult
    func add(title: String, queries: [String], icon: String = "pin.fill") -> String? {
        let title = title.trimmingCharacters(in: .whitespaces)
        let queries = queries.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !title.isEmpty else { return nil }
        if let existing = categories.first(where: { $0.title == title }) {
            setHidden(existing.id, false)
            return existing.id
        }
        let item = YouTubeCategory(id: "custom:\(UUID().uuidString)", title: title, icon: icon, queries: queries.isEmpty ? [title] : queries)
        categories.append(item)
        save()
        return item.id
    }

    func update(_ id: String, title: String, queries: [String]) {
        guard let i = categories.firstIndex(where: { $0.id == id }), !categories[i].isBuiltin else { return }
        let title = title.trimmingCharacters(in: .whitespaces)
        let queries = queries.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !title.isEmpty else { return }
        categories[i].title = title
        categories[i].queries = queries.isEmpty ? [title] : queries
        save()
    }

    /// 删除自定义分类（内置分类只能隐藏）。
    func remove(_ id: String) {
        categories.removeAll { $0.id == id && !$0.isBuiltin }
        usage[id] = nil
        save()
    }

    /// 恢复默认：内置分类全部显示、回到默认顺序，自定义分类保留在后面；清空使用记录。
    func reset() {
        let custom = categories.filter { !$0.isBuiltin }
        categories = Self.builtins + custom
        usage = [:]
        UserDefaults.standard.removeObject(forKey: Self.usageKey)
        save()
    }

    /// “音乐 MV, 现场” → ["音乐 MV", "现场"]；中英文逗号、顿号、换行都算分隔。
    static func parseQueries(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",，、\n")).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
