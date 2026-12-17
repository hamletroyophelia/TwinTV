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
    private(set) var state: State = .idle
    private(set) var reachedEnd = false
    /// 已有内容时正在刷新（保留旧内容，顶部显示进度）。
    private(set) var isRefreshing = false
    /// 每次刷新成功加一；网格据此滚回顶部。
    private(set) var refreshCount = 0

    private let fetchPage: @Sendable (_ page: Int, _ refresh: Bool) async throws -> FeedPage
    /// 推荐流的后处理（负反馈、去掉看过的、打散作者，见 RecTuning）；只有首页推荐设置它。
    /// 不为空也表示“这是推荐流”：卡片右键会多出“不感兴趣”。
    var refine: (@Sendable ([VideoCardItem]) -> [VideoCardItem])?
    var recommendPlatform: RecPlatform?
    /// 是否套用内容过滤（短视频、短剧、关键词、屏蔽 UP）。UP 空间、历史、收藏等明确的列表关掉。
    var contentFilter = true
    /// 连续几页被过滤得几乎为空时自动再取下一页，最多连取 3 页。
    private var autoFetches = 0
    private var nextPage = 1
    private var requesting = false
    private var generation: UInt64 = 0
    private var activeTask: Task<Void, Never>?

    struct FeedPage: Sendable {
        var items: [VideoCardItem]
        var noMore: Bool
    }

    init(unfiltered: Bool = false, fetchPage: @escaping @Sendable (_ page: Int, _ refresh: Bool) async throws -> FeedPage) {
        self.fetchPage = fetchPage
        contentFilter = !unfiltered
    }

    /// 取消在途分页或刷新请求。
    func cancel() {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        requesting = false
        isRefreshing = false
    }

    /// 首次进入页面时加载第一页；已加载过则什么也不做。
    func loadIfNeeded() {
        guard state == .idle else { return }
        requestData()
    }

    /// 对应上游 `requestData(refresh)`。刷新时会立刻取消上一次尚未返回的请求。
    func requestData(refresh: Bool = false) {
        if refresh {
            generation &+= 1
            activeTask?.cancel()
            activeTask = nil
            nextPage = 1
            reachedEnd = false
            requesting = false
        }
        guard !requesting, !reachedEnd else { return }
        requesting = true
        let page = nextPage
        nextPage += 1
        let token = generation
        if items.isEmpty { state = .loading } else if page == 1 { isRefreshing = true }
        activeTask = Task {
            do {
                let result = try await fetchPage(page, refresh)
                guard token == generation, !Task.isCancelled else { return }
                let refined = refine?(result.items) ?? result.items
                let kept = contentFilter ? FeedFilter.apply(refined) : refined
                if page == 1 {
                    if isRefreshing { refreshCount += 1 }
                    items = kept
                } else if !kept.isEmpty {
                    items += kept
                }
                // 预热新加载页的前 16 张封面进内存缓存，滚动时直接同步命中。
                let warmURLs = kept.prefix(16).compactMap(\.cover)
                if !warmURLs.isEmpty {
                    Task { await ImagePipeline.shared.prefetch(warmURLs, pixelWidth: 680) }
                }
                reachedEnd = result.noMore
                state = .loaded
                // 这一页大多被过滤掉了：接着取下一页，免得网格太短、滚动加载触发不了。
                if contentFilter, kept.count < 6, !result.items.isEmpty, !result.noMore, autoFetches < 3 {
                    autoFetches += 1
                    requesting = false
                    requestData()
                    return
                }
                autoFetches = 0
            } catch is CancellationError {
                return
            } catch {
                guard token == generation else { return }
                // 失败的页下次重试。
                nextPage = page
                state = .error((error as? BiliError)?.message ?? error.localizedDescription)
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
    }

    /// 网格滚动到接近末尾时调用，对应上游 `recyclingGrid->onNextPage`。
    func loadMoreIfNeeded(currentItem: VideoCardItem) {
        // 每张卡片出现时都会调用：只看末尾那几张（按 id），不在整个列表里逐个比较整张卡片。
        if items.suffix(Self.prefetchDistance).contains(where: { $0.id == currentItem.id }) {
            requestData()
        }
    }

    /// 预加载当前卡片后方即将滚入视口的 12 张封面图。
    func prefetchUpcomingCovers(after item: VideoCardItem, pixelWidth: Int = 680) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let start = idx + 1
        let end = min(items.count, start + 12)
        guard start < end else { return }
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
