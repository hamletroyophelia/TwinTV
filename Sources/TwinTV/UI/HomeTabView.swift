import AppKit
import SwiftUI

/// 首页，布局照 wiliwili `resources/xml/fragment/home_tab.xml`：
/// 顶部一排标签“直播 推荐 热门 追番 影视”（默认选中推荐，选中项为 B 站粉），右上角是搜索框。
struct HomeTabView: View {
    enum Tab: CaseIterable, Hashable {
        case live, recommend, hots, bangumi, cinema

        var title: String {
            switch self {
            case .live: tr("wiliwili/home/live/tab")
            case .recommend: tr("wiliwili/home/rcmd/tab")
            case .hots: tr("wiliwili/home/hots/tab")
            case .bangumi: tr("wiliwili/home/bangumi/tab")
            case .cinema: tr("wiliwili/home/cinema/tab")
            }
        }
    }

    @State private var tab: Tab = .recommend
    // 各标签的数据在首页存活期间保留，切换标签不重新请求（与 wiliwili 一致）。
    @State private var recommends = FeedPresenter.homeRecommends()
    @State private var hotsAll = FeedPresenter.hotsAll()
    @State private var bangumi = FeedPresenter.pgcHome(cinema: false)
    @State private var cinema = FeedPresenter.pgcHome(cinema: true)
    @State private var hotsHistory = FeedPresenter.oneShot { try await BiliAPI.getHotsHistory() }
    let onSelect: (VideoCardItem) -> Void
    var onSearch: () -> Void = {}
    // 推荐调节（RecommendTuner）的设置：任何一项变化都重新加载推荐。
    @AppStorage(RecConfig.key("mode", .bilibili)) private var recMode = RecMode.official.rawValue
    @AppStorage(RecConfig.key("preset", .bilibili)) private var recPreset = ""
    @AppStorage(RecConfig.key("period", .bilibili)) private var recPeriod = ""
    @AppStorage(RecConfig.key("strength", .bilibili)) private var recStrength = 60
    @AppStorage(RecTuning.smartRankKey) private var smartRank = true
    @AppStorage(RecTuning.antiClickbaitKey) private var antiClickbait = true
    @AppStorage(RecTuning.durationPrefKey) private var durationPref = RecDurationPreference.any.rawValue
    @AppStorage(RecTuning.watchTimeWeightKey) private var watchTimeWeight = 1.0
    @AppStorage(RecTuning.watchCountWeightKey) private var watchCountWeight = 1.0

    var body: some View {
        Group {
            switch tab {
            case .recommend:
                VideoGridView(presenter: recommends, onSelect: onSelect)
            case .hots:
                HomeHotsView(hotsAll: hotsAll, history: hotsHistory, onSelect: onSelect)
            case .bangumi:
                PGCTabView(cinema: false, recommend: bangumi, onSelect: onSelect)
            case .cinema:
                PGCTabView(cinema: true, recommend: cinema, onSelect: onSelect)
            case .live:
                LiveHomeView(onSelect: onSelect)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 顶栏浮在内容之上，网格从它下面滚过，透过玻璃能看到。
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .onChange(of: "\(recMode)|\(recPreset)|\(recPeriod)|\(recStrength)|\(smartRank)|\(antiClickbait)|\(durationPref)|\(watchTimeWeight)|\(watchCountWeight)") {
            recommends.requestData(refresh: true)
        }
    }

    private var header: some View {
        PageHeader {
            TwinTabBar(tabs: Tab.allCases, selection: $tab, title: \.title)
        } trailing: {
            HStack(spacing: TwinSpacing.sPlus) {
                if tab == .recommend { RecommendTunerButton(platform: .bilibili).transition(.opacity.combined(with: .scale(scale: 0.9))) }
                Button(action: onSearch) { SearchBox() }
                    .buttonStyle(.twinPress)
                    .frame(width: 280)
                    // ⌘F 由菜单栏“前往 › 搜索”统一提供。
            }
            .animation(TwinMotion.quick, value: tab)
        }
    }
}

/// 页面顶栏：左侧标签，右侧操作；顶部让出标题栏高度。所有一级页面共用，保证位置与边距一致。
struct PageHeader<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: TwinSpacing.m) {
            leading
            Spacer(minLength: 16)
            trailing
        }
        // 顶栏里的玻璃（标签栏、搜索框、按钮）共用一个玻璃容器：一次采样，靠近时边缘相融。
        .twinGlassGroup(spacing: TwinSpacing.s)
        .padding(.horizontal, TwinSpacing.page - 8)
        .padding(.top, TwinSpacing.titleBar - 26)
        .padding(.bottom, TwinSpacing.s)
    }
}

extension PageHeader where Trailing == EmptyView {
    init(@ViewBuilder leading: () -> Leading) {
        self.leading = leading()
        self.trailing = EmptyView()
    }
}

/// 热门，照 wiliwili `home_hots.xml`：二级标签“综合热门 排行榜 每周必看 入站必刷”。
struct HomeHotsView: View {
    enum Tab: CaseIterable, Hashable {
        case all, rank, weekly, history

        var title: String {
            switch self {
            case .all: tr("wiliwili/home/hots/t1")
            case .rank: tr("wiliwili/home/hots/t2")
            case .weekly: tr("wiliwili/home/hots/t3")
            case .history: tr("wiliwili/home/hots/t4")
            }
        }
    }

    @State private var tab: Tab = .all
    let hotsAll: FeedPresenter
    let history: FeedPresenter
    let onSelect: (VideoCardItem) -> Void
    @State private var rankZone: RankZone = .all
    @State private var rank = HomeHotsView.makeRankPresenter(rid: 0)
    @State private var weeklyIssues: [WeeklyIssue] = []
    @State private var weeklyNumber = 0
    @State private var weekly: FeedPresenter?
    @State private var weeklyError: String?
    @State private var hotTopics: [SearchHot] = []
    @State private var selectedHotTopic: String?
    @State private var hotTopicFeed: FeedPresenter?

    private static func makeRankPresenter(rid: Int) -> FeedPresenter {
        FeedPresenter { _, _ in
            let list = try await BiliAPI.getHotsRank(rid: rid)
            let items = list.enumerated().map { idx, raw in
                var item = VideoCardItem(hots: raw, index: idx)
                item.reason = "TOP \(idx + 1)"
                return item
            }
            return FeedPresenter.FeedPage(items: items, noMore: true)
        }
    }

    var body: some View {
        Group {
            if let hotTopicFeed, selectedHotTopic != nil {
                VideoGridView(presenter: hotTopicFeed, onSelect: onSelect).id(ObjectIdentifier(hotTopicFeed))
            } else {
                switch tab {
                case .all:
                    VideoGridView(presenter: hotsAll, onSelect: onSelect)
                case .rank:
                    VideoGridView(presenter: rank, onSelect: onSelect).id(rankZone)
                case .weekly:
                    if let weekly {
                        VideoGridView(presenter: weekly, onSelect: onSelect).id(weeklyNumber)
                    } else if let weeklyError {
                        TwinEmptyState(
                            systemImage: "exclamationmark.triangle",
                            message: weeklyError,
                            actionTitle: tr("wiliwili/home/common/refresh")
                        ) { Task { await loadWeeklyIssues() } }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        TwinSkeletonGrid()
                    }
                case .history:
                    VideoGridView(presenter: history, onSelect: onSelect)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: TwinSpacing.xs) {
                HStack {
                    TwinTabBar(tabs: Tab.allCases, selection: $tab, title: \.title, compact: true)
                    Spacer()
                    if let topic = selectedHotTopic {
                        HStack(spacing: TwinSpacing.xs) {
                            Label("热点：\(topic)", systemImage: "flame.fill")
                                .font(TwinFont.meta)
                                .foregroundStyle(TwinTheme.bilibiliText)
                                .lineLimit(1)
                            Button("清除") {
                                selectedHotTopic = nil
                                hotTopicFeed = nil
                            }
                            .buttonStyle(.twinPress)
                            .font(TwinFont.meta)
                        }
                    } else if tab == .rank {
                        Picker("", selection: $rankZone) {
                            ForEach(RankZone.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().frame(width: 110)
                    } else if tab == .weekly, !weeklyIssues.isEmpty {
                        Picker("", selection: $weeklyNumber) {
                            ForEach(weeklyIssues) { Text("\($0.name) \($0.subject)").tag($0.number) }
                        }
                        .labelsHidden().frame(width: 260)
                    }
                }
                if !hotTopics.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: TwinSpacing.xs) {
                            Label("实时热点", systemImage: "flame.fill")
                                .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                                .foregroundStyle(TwinTheme.bilibiliText)
                                .padding(.trailing, TwinSpacing.xs)
                            ForEach(Array(hotTopics.prefix(12).enumerated()), id: \.element.keyword) { idx, hot in
                                hotTopicChip(index: idx, hot: hot)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(.horizontal, TwinSpacing.page - 8)
            .padding(.bottom, 6)
        }
        .onChange(of: tab) {
            selectedHotTopic = nil
            hotTopicFeed = nil
        }
        .onChange(of: rankZone) {
            rank = Self.makeRankPresenter(rid: rankZone.rawValue)
        }
        .onChange(of: weeklyNumber) {
            let n = weeklyNumber
            weekly = .oneShot { try await BiliAPI.getHotsWeekly(number: n) }
        }
        .task {
            if hotTopics.isEmpty, let list = try? await BiliAPI.getSearchHots(limit: 12) {
                hotTopics = list.filter { !$0.keyword.isEmpty }
            }
        }
        .task(id: tab) {
            // 每周必看：先取期数列表，默认最新一期（与 wiliwili 一致）。
            guard tab == .weekly, weeklyIssues.isEmpty else { return }
            await loadWeeklyIssues()
        }
    }

    private func loadWeeklyIssues() async {
        weeklyError = nil
        do {
            let list = try await BiliAPI.getHotsWeeklyList()
            guard !Task.isCancelled else { return }
            if let latest = list.first {
                weeklyIssues = list
                weeklyNumber = latest.number
            } else {
                weeklyError = "暂无每周必看期数"
            }
        } catch {
            guard !error.isCancellation else { return }
            weeklyError = error.twinUserMessage
        }
    }

    private func hotTopicChip(index: Int, hot: SearchHot) -> some View {
        let label = hot.showName.isEmpty ? hot.keyword : hot.showName
        let isSelected = selectedHotTopic == hot.keyword
        return TwinChip(
            title: "\(index + 1). \(label)",
            selected: isSelected,
            accent: TwinTheme.bilibili
        ) {
            if isSelected {
                selectedHotTopic = nil
                hotTopicFeed = nil
            } else {
                let kw = hot.keyword
                selectedHotTopic = kw
                hotTopicFeed = FeedPresenter { page, _ in
                    let res = try await BiliAPI.search(keyword: kw, type: "video", page: page, order: .totalrank)
                    let items = res.result.enumerated().map { VideoCardItem(search: $0.element, index: page * 1000 + $0.offset) }
                    return FeedPresenter.FeedPage(items: items, noMore: items.isEmpty || page >= 5)
                }
            }
        }
    }
}

/// 首页右上角的搜索框（点击进入搜索页，⌘F），玻璃胶囊，与标签栏同高。
struct SearchBox: View {
    var body: some View {
        HStack(spacing: TwinSpacing.s) {
            Image(systemName: "magnifyingglass").font(.system(size: TwinFont.Size.small, weight: .semibold))
            Text(tr("wiliwili/home/common/search")).font(TwinFont.body)
            Spacer()
            Text("⌘F").font(TwinFont.caption).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, TwinSpacing.mPlus)
        .frame(height: 36)
        .contentShape(Capsule())
        .twinGlass(in: Capsule(), interactive: true)
    }
}

/// 尚未移植的页面。
struct ComingSoonView: View {
    let title: String

    var body: some View {
        VStack(spacing: TwinSpacing.s) {
            Text(title).font(.title3.weight(.semibold))
            Text("正在从 wiliwili 移植").foregroundStyle(TwinTheme.fontGrey)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
