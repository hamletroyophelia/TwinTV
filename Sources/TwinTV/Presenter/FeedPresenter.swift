import Foundation
import Observation

/// 分页视频网格的通用状态，对应 wiliwili `RecyclingGrid` 的数据源与错误显示，以及 `Presenter` 的请求去重。
///
/// 上游规则：
/// - `CHECK_AND_SET_REQUEST`：已有请求在进行时，新的请求直接忽略。
/// - 返回第 1 页时整体替换数据源；其余页追加（空结果不追加）。
/// - 出错时网格显示错误文案。
///
/// 刷新会让 `generation` 加一；旧请求返回时代次不符，结果直接丢弃，避免刷新后又被旧页追加。
@MainActor
@Observable
final class FeedPresenter {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case error(String)
    }

    private(set) var items: [VideoCardItem] = []
    /// 缓存过滤广告后的列表：网格重绘时直接读取，避免每次 `body` 求值都 O(N) 过滤整表。
    private(set) var nonAdItems: [VideoCardItem] = []
    private(set) var state: State = .idle
    private(set) var reachedEnd = false
    /// 已有内容时正在刷新（保留旧内容，顶部显示进度）。
    private(set) var isRefreshing = false
    /// 每次刷新成功加一；网格据此滚回顶部。
    private(set) var refreshCount = 0

    /// `item.id -> index` 映射，让滚动时的触底检测与预加载从 O(N) 线性扫描降为 O(1)。
    private var itemIndexByID: [String: Int] = [:]
    /// 已提交预加载的最远下标，避免连续卡片 `onAppear` 反复重复提交同一批封面。
    private(set) var lastPrefetchedEndIndex = 0

    /// 游标与该页的卡片一起提交。取消、出错或被刷新的请求不能推进任何平台的下一页。
    struct Cursor: Sendable {
        var token: String?
        var history: HistoryCursor?
        var playlist: PlaylistCursor?
    }

    @ObservationIgnored private var nextCursor = Cursor()
    @ObservationIgnored private var visitedTokens = Set<String>()
    var playlistNext: PlaylistCursor? { nextCursor.playlist }
    private(set) var notice: String?
    private(set) var emptyMessage: String?
    private var retryRefresh = false
    private let fetchPage: @Sendable (_ page: Int, _ refresh: Bool, _ cursor: Cursor) async throws -> FeedPage
    /// 推荐流的后处理（负反馈、去掉看过的、打散作者，见 RecTuning）；只有首页推荐设置它。
    /// 不为空也表示“这是推荐流”：卡片右键会多出“不感兴趣”。
    var refine: (@Sendable ([VideoCardItem]) -> [VideoCardItem])?
    var recommendPlatform: RecPlatform?
    /// 是否套用内容过滤（短视频、短剧、关键词、屏蔽 UP）。UP 空间、历史、收藏等明确的列表关掉。
    var contentFilter = true
    /// 连续几页被过滤得几乎为空时自动再取下一页，最多连取 3 页。
    private var autoFetches = 0
    private var nextPage = 1
    private(set) var requesting = false
    private var generation: UInt64 = 0
    private var activeTask: Task<Void, Never>?

    struct FeedPage: Sendable {
        var items: [VideoCardItem]
        var noMore: Bool
        var next = Cursor()
        var notice: String?
        var emptyMessage: String?
    }

    init(unfiltered: Bool = false, fetchPage: @escaping @Sendable (_ page: Int, _ refresh: Bool) async throws -> FeedPage) {
        self.fetchPage = { page, refresh, _ in try await fetchPage(page, refresh) }
        contentFilter = !unfiltered
    }

    init(unfiltered: Bool = false, paged: @escaping @Sendable (Int, Bool, Cursor) async throws -> FeedPage) {
        fetchPage = paged
        contentFilter = !unfiltered
    }

    static func playlist(_ first: PlaylistCursor) -> FeedPresenter {
        FeedPresenter(unfiltered: true) { _, refresh, cursor in
            let result = try await (cursor.playlist ?? first).fetch(refresh: refresh)
            return FeedPage(items: result.cards, noMore: result.next == nil, next: .init(playlist: result.next))
        }
    }

    /// 取消在途分页或刷新请求。
    func cancel() {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        requesting = false
        isRefreshing = false
        autoFetches = 0
        if state == .loading { state = items.isEmpty ? .idle : .loaded }
    }

    /// 首次进入页面时加载第一页；已加载过则什么也不做。
    func loadIfNeeded() {
        guard state == .idle else { return }
        requestData()
    }

    func retry() { requestData(refresh: retryRefresh) }

    /// 对应上游 `requestData(refresh)`。刷新时会立刻取消上一次尚未返回的请求。
    func requestData(refresh: Bool = false) {
        if refresh {
            generation &+= 1
            activeTask?.cancel()
            activeTask = nil
            autoFetches = 0
            requesting = false
        }
        guard !requesting, refresh || !reachedEnd else { return }
        requesting = true
        let page = refresh ? 1 : nextPage
        let token = generation
        state = items.isEmpty ? .loading : .loaded
        isRefreshing = page == 1 && !items.isEmpty
        let refineFn = refine
        let filterOn = contentFilter
        let cursor = page == 1 ? Cursor() : nextCursor
        activeTask = Task {
            do {
                let result = try await fetchPage(page, refresh, cursor)
                guard token == generation, !Task.isCancelled else { return }
                if page > 1, let next = result.next.token, !result.noMore, visitedTokens.contains(next) {
                    throw BiliError(message: "平台返回了重复页面，请刷新列表。", code: -1)
                }
                // 推荐重排（标题二元组相似度、多因子打分）与内容过滤正则在后台线程执行，避免翻页落盘时卡顿主线程滚动。
                let kept: [VideoCardItem]
                if refineFn != nil || filterOn {
                    let rawItems = result.items
                    kept = await Task.detached(priority: .userInitiated) {
                        let refined = refineFn?(rawItems) ?? rawItems
                        return filterOn ? FeedFilter.apply(refined) : refined
                    }.value
                } else {
                    kept = result.items
                }
                guard token == generation, !Task.isCancelled else { return }
                nextPage = page + 1
                nextCursor = result.next
                if page == 1 {
                    visitedTokens.removeAll()
                    notice = result.notice
                    if isRefreshing { refreshCount += 1 }
                } else if let message = result.notice {
                    notice = message
                }
                emptyMessage = result.emptyMessage
                if let next = nextCursor.token { visitedTokens.insert(next) }
                var ids = Set<String>()
                let additions = kept.filter { (page == 1 || itemIndexByID[$0.id] == nil) && ids.insert($0.id).inserted }
                if page == 1 { replaceItems(additions) }
                else if !additions.isEmpty { appendItems(additions) }
                // 预热新加载页的前 16 张封面进内存缓存，滚动时直接同步命中。
                let warmCount = min(additions.count, 16)
                let warmURLs = additions.prefix(warmCount).compactMap(\.cover)
                if page == 1 {
                    lastPrefetchedEndIndex = max(lastPrefetchedEndIndex, warmCount)
                }
                if !warmURLs.isEmpty {
                    Task { await ImagePipeline.shared.prefetch(warmURLs, pixelWidth: 680) }
                }
                reachedEnd = result.noMore
                state = .loaded
                // 这一页大多被过滤掉了：接着取下一页，免得网格太短、滚动加载触发不了。
                let sparse = additions.allSatisfy(\.isAd) || (contentFilter && additions.count < 6 && !result.items.isEmpty)
                if sparse, !result.noMore, autoFetches < 3 {
                    autoFetches += 1
                    requesting = false
                    requestData()
                    return
                }
                autoFetches = 0
            } catch {
                guard token == generation else { return }
                if error.isCancellation {
                    state = items.isEmpty ? .idle : .loaded
                } else {
                    retryRefresh = refresh
                    state = .error(error.twinUserMessage)
                }
            }
            if token == generation {
                requesting = false
                isRefreshing = false
            }
        }
    }

    /// 从当前列表里去掉一些卡片（例如屏蔽了某个 UP 主后）。
    func remove(where shouldRemove: (VideoCardItem) -> Bool) {
        items.removeAll(where: shouldRemove)
        rebuildIndices()
        lastPrefetchedEndIndex = min(lastPrefetchedEndIndex, items.count)
    }

    private func replaceItems(_ newItems: [VideoCardItem]) {
        items = newItems
        lastPrefetchedEndIndex = 0
        rebuildIndices()
    }

    private func appendItems(_ newItems: [VideoCardItem]) {
        let offset = items.count
        items += newItems
        if newItems.contains(where: \.isAd) {
            nonAdItems += newItems.filter { !$0.isAd }
        } else {
            nonAdItems += newItems
        }
        itemIndexByID.reserveCapacity(items.count)
        for (i, item) in newItems.enumerated() {
            itemIndexByID[item.id] = offset + i
        }
    }

    private func rebuildIndices() {
        nonAdItems = items.contains(where: \.isAd) ? items.filter { !$0.isAd } : items
        var map: [String: Int] = [:]
        map.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            map[item.id] = i
        }
        itemIndexByID = map
    }

    /// 网格滚动到接近末尾时调用，对应上游 `recyclingGrid->onNextPage`。
    func loadMoreIfNeeded(currentItem: VideoCardItem) {
        guard state == .loaded, let idx = itemIndexByID[currentItem.id] else { return }
        if idx >= items.count - Self.prefetchDistance {
            requestData()
        }
    }

    /// 预加载当前卡片后方即将滚入视口的 12 张封面图；跳过已提交过预加载的区间，避免重复派发。
    func prefetchUpcomingCovers(after item: VideoCardItem, pixelWidth: Int = 680) {
        guard let idx = itemIndexByID[item.id] else { return }
        let start = max(idx + 1, lastPrefetchedEndIndex)
        let end = min(items.count, idx + 1 + 12)
        guard start < end else { return }
        lastPrefetchedEndIndex = end
        let urls = items[start..<end].compactMap(\.cover)
        guard !urls.isEmpty else { return }
        Task { await ImagePipeline.shared.prefetch(urls, pixelWidth: pixelWidth) }
    }

    /// 距离末尾还剩多少张卡片时开始请求下一页。
    /// 提前约 5 行开始预加载下一页，高速滚动时也不断流。
    private static let prefetchDistance = 20
}

extension FeedPresenter {
    /// 首页推荐，移植自 wiliwili `Home` presenter（`presenter/home_recommends.cpp`）。
    ///
    /// 上游：首页（V1）每页 30 条，精选 10 条；刷新时从第 1 页重新计数。
    /// 上游的 `requestRecommendVideoList` 实际传给接口的 fresh_type 恒为 0，这里保持一致。
    ///
    /// 与上游不同（推荐质量优化）：
    /// - 按网页版的语义传刷新类型：首次 0、手动刷新 3、滚动加载 4，fresh_idx 在每次手动刷新后继续递增，
    ///   服务端据此给出新的一批，而不是反复返回同一批；
    /// - 本次会话里已经出现过的视频不再重复出现（刷新与翻页都去重）。
    static func homeRecommends(type: BiliAPI.FeedVersion = .v1) -> FeedPresenter {
        let state = RecommendState()
        let box = MixerBox()
        let presenter = FeedPresenter { page, refresh in
            let num = type == .v1 ? 30 : 10
            // 推荐调节（Core/InterestProfile.swift）：每次刷新按当前设置重新建混排器；官方推荐时为 nil。
            let config = RecConfig.current(.bilibili)
            if page == 1 { await box.set(BiliRecPlan.mixer(config)) }
            let mixer = await box.mixer
            var official: [VideoCardItem] = []
            var officialError: Error?
            if mixer == nil || config.strength < 100 {
                do {
                    let (index, freshType) = await state.next(page: page, refresh: refresh)
                    let result = try await BiliAPI.getRecommend(
                        index: index, num: num, freshType: freshType, feedVersion: type)
                    let base = index * 1000
                    let fresh = await state.filterSeen(result.item)
                    official = fresh.enumerated().map { VideoCardItem(recommend: $0.element, index: base + $0.offset) }
                } catch {
                    officialError = error
                }
            }
            guard let mixer else {
                if let officialError { throw officialError }
                return FeedPage(items: official, noMore: false)
            }
            let items = await mixer.page(official: official, strength: config.strength, size: num)
            if items.isEmpty, let officialError { throw officialError }
            let exhausted = await mixer.exhausted
            return FeedPage(items: items, noMore: items.isEmpty || (config.strength >= 100 && exhausted))
        }
        presenter.recommendPlatform = .bilibili
        presenter.refine = { RecTuning.refine($0, platform: .bilibili) }
        return presenter
    }

    /// 综合热门，移植自 wiliwili `HomeHotsAllRequest`（`presenter/home_hots_all.cpp`），每页 40 条。
    static func hotsAll() -> FeedPresenter {
        FeedPresenter { page, _ in
            let result = try await BiliAPI.getHotsAll(index: page, num: 40)
            let base = (page - 1) * 1000
            let items = result.list.enumerated().map { VideoCardItem(hots: $0.element, index: base + $0.offset) }
            return FeedPage(items: items, noMore: result.noMore)
        }
    }
}

/// 首页推荐的请求序号与去重记录。只在 FeedPresenter 串行的请求里访问。
private actor RecommendState {
    private var freshIndex = 0
    private var started = false
    private var seen = Set<String>()
    /// 去重记录的上限：足够覆盖一次较长的浏览，又不会无限增长。
    private static let seenLimit = 3000

    func next(page: Int, refresh: Bool) -> (index: Int, freshType: Int) {
        freshIndex += 1
        defer { started = true }
        if !started { return (freshIndex, 0) }
        return (freshIndex, refresh || page == 1 ? 3 : 4)
    }

    func filterSeen(_ items: [RecommendVideo]) -> [RecommendVideo] {
        if seen.count > Self.seenLimit { seen.removeAll() }
        return items.filter { item in
            let key = item.bvid.isEmpty ? "\(item.id)" : item.bvid
            return seen.insert(key).inserted
        }
    }
}
