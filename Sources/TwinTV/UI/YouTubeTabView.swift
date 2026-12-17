import SwiftUI

/// YouTube 的一级页面（首页 / 订阅 / 媒体库），与哔哩哔哩的页面用同一套网格、卡片、刷新与分页
/// （`VideoGridView` + `FeedPresenter`），只是数据来源不同，操作方式完全一致。
struct YouTubeSectionView: View {
    enum Page: Hashable {
        case home, subscriptions, library
    }

    /// 首页的分类。“为你推荐”是个人首页（或推荐调节的混排）；“直播”是直播搜索；
    /// 其余每个分类有几组搜索词，按内容语言取词、几组结果穿插成一个流（比单个英文词的搜索结果丰富得多）。
    enum Topic: String, CaseIterable, Hashable {
        case forYou = "为你推荐", live = "直播", music = "音乐", gaming = "游戏", tech = "科技", knowledge = "知识",
            anime = "动画", news = "新闻", sports = "体育", movies = "影视", food = "美食", travel = "旅行"
        var title: String { rawValue }
        var icon: String {
            switch self {
            case .forYou: "sparkles"
            case .live: "dot.radiowaves.left.and.right"
            case .music: "music.note"
            case .gaming: "gamecontroller.fill"
            case .tech: "cpu"
            case .knowledge: "book.fill"
            case .anime: "sparkles.tv"
            case .news: "newspaper.fill"
            case .sports: "sportscourt.fill"
            case .movies: "film.fill"
            case .food: "fork.knife"
            case .travel: "airplane"
            }
        }

        /// 各语言的搜索词：[中文, 英文, 日文]。
        private var table: [[String]] {
            switch self {
            case .forYou: [[], [], []]
            case .live: [["直播"], ["live"], ["ライブ配信"]]
            case .music: [["音乐 MV", "现场 演唱", "华语 新歌"], ["music video", "live performance", "new music"], ["音楽 MV", "ライブ 映像", "新曲"]]
            case .gaming: [["游戏 实况", "游戏 评测", "电竞 集锦"], ["gameplay", "game review", "esports highlights"], ["ゲーム実況", "ゲーム レビュー", "eスポーツ"]]
            case .tech: [["科技 评测", "数码 开箱", "AI 人工智能"], ["tech review", "unboxing", "AI explained"], ["ガジェット レビュー", "開封", "AI 解説"]]
            case .knowledge: [["科普", "纪录片", "历史 讲解"], ["science explained", "documentary", "history explained"], ["科学 解説", "ドキュメンタリー", "歴史 解説"]]
            case .anime: [["动画 混剪", "新番 解说", "动漫"], ["anime", "anime review", "animation"], ["アニメ", "アニメ 考察", "アニメ PV"]]
            case .news: [["新闻 今日", "时事 分析", "财经 新闻"], ["news today", "world news", "news analysis"], ["ニュース 今日", "時事 解説", "経済 ニュース"]]
            case .sports: [["体育 集锦", "NBA 集锦", "足球 集锦"], ["sports highlights", "NBA highlights", "football highlights"], ["スポーツ ハイライト", "プロ野球 ハイライト", "サッカー ハイライト"]]
            case .movies: [["电影 预告", "影评", "电影 解说"], ["official trailer", "movie review", "film essay"], ["映画 予告", "映画 レビュー", "映画 解説"]]
            case .food: [["美食 做饭", "探店", "街头美食"], ["cooking", "street food", "recipe"], ["料理", "グルメ", "レシピ"]]
            case .travel: [["旅行 vlog", "城市 漫步", "自驾"], ["travel vlog", "city walk", "road trip"], ["旅行 vlog", "街歩き", "旅"]]
            }
        }

        func queries(_ language: String) -> [String] {
            switch language {
            case "zh": table[0]
            case "ja": table[2]
            default: table[1]
            }
        }
    }

    /// 分类内容的语言："auto"（跟随系统）/ "zh" / "en" / "ja"。
    static let contentLanguageKey = "youtube.contentLanguage"

    static func resolvedLanguage(_ setting: String) -> String {
        if setting != "auto" { return setting }
        let preferred = Locale.preferredLanguages.first ?? "en"
        return preferred.hasPrefix("zh") ? "zh" : preferred.hasPrefix("ja") ? "ja" : "en"
    }

    /// 媒体库的分栏：历史、稍后观看（WL）、喜欢的视频（LL）。
    enum Library: String, CaseIterable, Hashable {
        case history = "历史记录", later = "稍后观看", liked = "喜欢的视频"
        var title: String { rawValue }
        var browseID: String {
            switch self {
            case .history: "FEhistory"
            case .later: "VLWL"
            case .liked: "VLLL"
            }
        }
    }

    enum SubTab: String, CaseIterable, Hashable {
        case videos, posts
        var title: String { self == .videos ? "视频" : "帖子" }
    }

    /// YouTube 排行榜分区。
    enum ChartCategory: String, CaseIterable, Hashable {
        case all = "全站热榜"
        case music = "音乐榜"
        case gaming = "游戏榜"
        case tech = "科技榜"
        case knowledge = "知识榜"
        case movies = "影视榜"

        var title: String { rawValue }

        func queries(_ language: String) -> [String] {
            switch self {
            case .all:
                switch language {
                case "zh": ["热门 视频", "今日 热点", "精选 热门"]
                case "ja": ["急上昇 動画", "人気 動画", "話題"]
                default: ["trending now", "viral videos", "most popular"]
                }
            case .music: Topic.music.queries(language)
            case .gaming: Topic.gaming.queries(language)
            case .tech: Topic.tech.queries(language)
            case .knowledge: Topic.knowledge.queries(language)
            case .movies: Topic.movies.queries(language)
            }
        }
    }

    static let trendingID = "system:trending"
    static let chartsID = "system:charts"

    let page: Page
    let onSelect: (VideoCardItem) -> Void
    @State private var account = YouTubeAccount.shared
    @State private var confirmLogout = false
    @Environment(\.openSettings) private var openSettings
    /// 选中的分类 id（YouTubeCategoryStore）；默认“为你推荐”。
    @State private var selectedID = YouTubeCategoryStore.forYouID
    @State private var categories = YouTubeCategoryStore.shared
    @State private var managing = false
    @State private var subTab: SubTab = .videos
    @State private var postFeed: CommunityPostPresenter?
    @State private var library: Library = .history
    @State private var query = ""
    @State private var submitted = ""
    @State private var searchFilter: YouTubeAPI.SearchFilter = .relevance
    @State private var feed: FeedPresenter?
    /// 分类页的排序。
    @State private var topicSort: YouTubeAPI.SearchFilter = .relevance
    @State private var chartCategory: ChartCategory = .all
    @AppStorage(Self.contentLanguageKey) private var contentLanguage = "auto"
    @AppStorage(RecConfig.key("mode", .youtube)) private var recMode = RecMode.official.rawValue
    @AppStorage(RecConfig.key("preset", .youtube)) private var recPreset = ""
    @AppStorage(RecConfig.key("period", .youtube)) private var recPeriod = ""
    @AppStorage(RecConfig.key("strength", .youtube)) private var recStrength = 60
    @AppStorage(RecTuning.smartRankKey) private var smartRank = true
    @AppStorage(RecTuning.antiClickbaitKey) private var antiClickbait = true
    @AppStorage(RecTuning.durationPrefKey) private var durationPref = RecDurationPreference.any.rawValue
    @AppStorage(RecTuning.watchTimeWeightKey) private var watchTimeWeight = 1.0
    @AppStorage(RecTuning.watchCountWeightKey) private var watchCountWeight = 1.0

    var body: some View {
        Group {
            if needsLogin {
                loginPrompt
            } else if page == .subscriptions, submitted.isEmpty, subTab == .posts, let postFeed {
                CommunityPostFeedView(
                    presenter: postFeed,
                    onSelectVideo: onSelect,
                    topPadding: TwinSpacing.s,
                    emptyMessage: "暂无订阅频道的社区帖子，可先浏览几个频道或稍后刷新"
                ).id(ObjectIdentifier(postFeed))
            } else if let feed {
                VideoGridView(presenter: feed, onSelect: onSelect).id(ObjectIdentifier(feed))
            } else {
                TwinSkeletonGrid()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                header
                if account.sessionExpired, page == .home { expiredBanner }
            }
        }
        .task(id: feedKey) { rebuildFeed() }
        .onChange(of: account.isLoggedIn) { _, _ in
            selectedID = YouTubeCategoryStore.forYouID
        }
        // 进入首页时按使用情况重排分类（不在眼前跳动）；选中的分类被隐藏 / 删除时回到“为你推荐”。
        .onAppear { if page == .home { categories.refreshOrder() } }
        .onChange(of: categories.visible) { _, list in
            if !isSystemChip, !list.contains(where: { $0.id == selectedID }) { selectedID = YouTubeCategoryStore.forYouID }
        }
    }

    /// 网页登录（Cookie）或浏览器 OAuth 登录任一即可。
    private var loggedIn: Bool { account.isLoggedIn }
    /// 只有 OAuth 登录时，订阅与媒体库走官方 Data API（没有历史记录与稍后观看）。
    private var libraryTabs: [Library] { Library.allCases }

    /// “为你推荐”始终可用：没有个人首页时用本机观看记录、喜欢与订阅推荐，什么都没有时是热门话题混排。
    private var showsForYou: Bool { true }

    private var needsLogin: Bool { page != .home && (!loggedIn || account.sessionExpired) }

    private var feedKey: String {
        "\(page)|\(selectedID)|\(library.rawValue)|\(submitted)|\(searchFilter.rawValue)|\(account.sessionVersion)"
            + "|\(current?.queries.joined(separator: ",") ?? "")|\(topicSort.rawValue)|\(chartCategory.rawValue)|\(contentLanguage)"
            + (page == .home && isForYou ? "|\(recMode)|\(recPreset)|\(recPeriod)|\(recStrength)|\(smartRank)|\(antiClickbait)|\(durationPref)|\(watchTimeWeight)|\(watchCountWeight)" : "")
    }

    private func rebuildFeed() {
        if !submitted.isEmpty {
            feed = .youtubeSearch(submitted, filter: searchFilter)
            return
        }
        switch page {
        case .home:
            let language = Self.resolvedLanguage(contentLanguage)
            if selectedID == Self.trendingID {
                feed = .youtubeTrending(language: language)
            } else if selectedID == Self.chartsID {
                feed = .youtubeCharts(category: chartCategory, language: language)
            } else if let category = current {
                if category.topic == .live {
                    feed = .youtubeSearch(Topic.live.queries(language).first ?? "live", filter: .live)
                } else {
                    // 内置分类按内容语言取词；自定义分类与常看频道用自己的关键词。
                    feed = .youtubeCategory(category.topic?.queries(language) ?? category.queries, filter: topicSort)
                }
            } else {
                feed = .youtubeHome(loggedIn: account.isLoggedIn && !account.sessionExpired)
            }
        case .subscriptions:
            if account.isLoggedIn {
                feed = .youtubeBrowse("FEsubscriptions")
                postFeed = .youtubeFeed()
            } else {
                feed = nil
                postFeed = nil
            }
        case .library:
            if account.isLoggedIn { feed = .youtubeBrowse(library.browseID) }
            else { feed = nil }
        }
    }

    private var header: some View {
        PageHeader {
            if !submitted.isEmpty {
                HStack(spacing: TwinSpacing.s) {
                    TwinBackButton { submitted = ""; query = ""; searchFilter = .relevance }
                    Text("搜索：\(submitted)").font(TwinFont.sectionTitle).lineLimit(1)
                    if page == .home {
                        Button {
                            if let id = categories.add(title: submitted, queries: [submitted]) { selectedID = id }
                            submitted = ""; query = ""
                        } label: {
                            Label("固定为分类", systemImage: "pin").font(TwinFont.label)
                                .padding(.horizontal, TwinSpacing.m).frame(height: 28).contentShape(Capsule())
                        }
                        .buttonStyle(.twinPress)
                        .twinGlass(in: Capsule(), interactive: true)
                        .help("把这个搜索加到首页的分类里")
                    }
                    TwinFilterMenu(
                        systemImage: "line.3.horizontal.decrease", options: YouTubeAPI.SearchFilter.allCases,
                        selection: $searchFilter, title: \.title)
                }
            } else {
                switch page {
                case .home:
                    // 话题条：图标 + 文字的胶囊；放不下时横向滚动，两端留出边距，选中的胶囊不会被裁掉。
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            TwinChip(
                                title: Topic.forYou.title, systemImage: Topic.forYou.icon, selected: isForYou,
                                accent: TwinTheme.youtube
                            ) { withAnimation(TwinMotion.quick) { selectedID = YouTubeCategoryStore.forYouID } }
                            TwinChip(
                                title: "热点", systemImage: "flame.fill", selected: selectedID == Self.trendingID,
                                accent: TwinTheme.youtube
                            ) { withAnimation(TwinMotion.quick) { selectedID = Self.trendingID } }
                            TwinChip(
                                title: "排行榜", systemImage: "trophy.fill", selected: selectedID == Self.chartsID,
                                accent: TwinTheme.youtube
                            ) { withAnimation(TwinMotion.quick) { selectedID = Self.chartsID } }
                            ForEach(categories.visible) { categoryChip($0) }
                            manageButton
                        }
                        .padding(.horizontal, TwinSpacing.xs)
                        .padding(.vertical, TwinSpacing.xs)
                    }
                    // 裁在自己的宽度内（之前不裁，胶囊会滑到右边的搜索框下面）；放不下时右端渐隐，提示还能横向滚动。
                    .mask {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: TwinSpacing.l)
                        }
                    }
                case .subscriptions:
                    TwinTabBar(tabs: SubTab.allCases, selection: $subTab, title: \.title, accent: TwinTheme.youtube)
                case .library:
                    TwinTabBar(tabs: libraryTabs, selection: $library, title: \.title, accent: TwinTheme.youtube)
                }
            }
        } trailing: {
            HStack(spacing: TwinSpacing.sPlus) {
                HStack(spacing: TwinSpacing.s) {
                    Image(systemName: "magnifyingglass").font(.system(size: TwinFont.Size.small, weight: .semibold))
                    TextField("搜索 YouTube", text: $query)
                        .textFieldStyle(.plain)
                        .font(TwinFont.body)
                        .onSubmit { submitted = query.trimmingCharacters(in: .whitespaces) }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, TwinSpacing.mPlus)
                .frame(width: 240, height: 36)
                .twinGlass(in: Capsule(), interactive: true)
                if page == .home, submitted.isEmpty {
                    if isForYou {
                        RecommendTunerButton(platform: .youtube)
                    } else if selectedID == Self.chartsID {
                        TwinFilterMenu(
                            systemImage: "trophy", options: ChartCategory.allCases,
                            selection: $chartCategory, title: \.title)
                    } else if selectedID != Self.trendingID, current?.topic != .live {
                        // 分类页的排序：综合（几组搜索词穿插）/ 最新 / 最多观看 / 直播。
                        TwinFilterMenu(
                            systemImage: "arrow.up.arrow.down", options: YouTubeAPI.SearchFilter.allCases,
                            selection: $topicSort, title: \.title)
                    }
                }
                accountButton
            }
        }
    }

    private var isForYou: Bool { selectedID == YouTubeCategoryStore.forYouID }
    private var isSystemChip: Bool { isForYou || selectedID == Self.trendingID || selectedID == Self.chartsID }
    /// 选中的分类；系统内置入口时为 nil。
    private var current: YouTubeCategory? { isSystemChip ? nil : categories.category(selectedID) }

    private func categoryChip(_ item: YouTubeCategory) -> some View {
        TwinChip(title: item.title, systemImage: item.icon, selected: item.id == selectedID, accent: TwinTheme.youtube) {
            categories.noteUse(item.id)
            withAnimation(TwinMotion.quick) { selectedID = item.id }
        }
        .help(item.isChannel ? "常看的频道（自动加入）" : item.isBuiltin ? "" : "关键词：" + item.queries.joined(separator: "、"))
        .contextMenu {
            if item.isChannel {
                Button("固定为分类", systemImage: "pin") {
                    if let id = categories.add(title: item.title, queries: item.queries, icon: "person.crop.circle.fill") { selectedID = id }
                }
            } else {
                Button("隐藏这个分类", systemImage: "eye.slash") { categories.setHidden(item.id, true) }
                if !item.isBuiltin {
                    Button("删除这个分类", systemImage: "trash", role: .destructive) { categories.remove(item.id) }
                }
            }
            Divider()
            Button("管理分类…", systemImage: "slider.horizontal.3") { managing = true }
        }
    }

    /// 分类条末尾的“管理分类”：显示 / 隐藏、拖动排序、新建、动态调整的开关。
    private var manageButton: some View {
        Button { managing = true } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                .foregroundStyle(TwinTheme.textSoft)
                .frame(width: 30, height: 30)
                .background(TwinTheme.fillStrong, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.twinPress)
        .twinIconLabel("管理分类")
        .popover(isPresented: $managing, arrowEdge: .bottom) {
            YouTubeCategoryManager { id in
                selectedID = id
                managing = false
            }
        }
    }

    /// 账号菜单：已登录时显示状态与“退出登录…”（需确认，避免点一下就退出）；未登录时去浏览器登录 / 导入。
    private var accountButton: some View {
        Menu {
            if loggedIn {
                Text("已登录 YouTube")
                Divider()
                Button("退出登录…", role: .destructive) { confirmLogout = true }
            } else {
                Button("在默认浏览器中登录 YouTube") { BrowserCookieImporter.openSignInPage() }
                Button("导入浏览器的登录…") { openSettings() }
            }
        } label: {
            Image(systemName: loggedIn ? "person.crop.circle.fill" : "person.crop.circle")
                .font(.system(size: TwinFont.Size.title, weight: .medium))
                .foregroundStyle(loggedIn ? TwinTheme.youtubeText : .primary)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .twinGlass(in: Circle(), interactive: true)
        .help(loggedIn ? "YouTube 账号" : "登录 YouTube")
        .confirmationDialog("退出 YouTube 账号？", isPresented: $confirmLogout) {
            Button("退出登录", role: .destructive) { Task { await account.logout() } }
        } message: {
            Text("退出后需要重新在浏览器登录并导入。")
        }
    }

    /// 登录过期：首页仍可看话题与替代推荐，顶部提示重新导入。
    private var expiredBanner: some View {
        HStack(spacing: TwinSpacing.sPlus) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(TwinTheme.youtubeText)
            Text("YouTube 登录已过期，个人推荐、订阅和媒体库暂时不可用。在浏览器里打开 YouTube 确认已登录，再重新导入。")
                .font(TwinFont.meta).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 8)
            Button("重新导入…") { openSettings() }
                .buttonStyle(.borderedProminent).tint(TwinTheme.youtube).controlSize(.small)
        }
        .padding(.horizontal, TwinSpacing.mPlus).padding(.vertical, TwinSpacing.sPlus)
        .background(TwinTheme.youtube.opacity(0.08), in: RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
        .padding(.horizontal, 20).padding(.bottom, TwinSpacing.s)
    }

    private var loginPrompt: some View {
        VStack(spacing: TwinSpacing.mPlus) {
            Image(systemName: "play.rectangle.on.rectangle").font(.system(size: 40)).foregroundStyle(.secondary)
            if account.sessionExpired {
                Text("YouTube 登录已过期（浏览器里的登录已更新或已退出）").font(TwinFont.body.weight(.medium))
            }
            Text(page == .subscriptions ? "登录后查看订阅的频道更新" : "登录后查看历史记录、稍后观看和喜欢的视频")
                .font(TwinFont.body).foregroundStyle(.secondary)
            YouTubeBrowserLogin(compact: true).frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// continuation token 在两次请求之间保留；刷新（第 1 页）时清空。
private actor YouTubeContinuation {
    var token: String?
    func set(_ t: String?) { token = t }
}

extension FeedPresenter {
    static func youtubeBrowse(_ browseID: String, params: String? = nil) -> FeedPresenter {
        let box = YouTubeContinuation()
        return FeedPresenter { page, _ in
            if page == 1 { await box.set(nil) }
            let result = try await YouTubeAPI.browse(
                browseID, params: page == 1 ? params : nil, continuation: page == 1 ? nil : await box.token)
            await box.set(result.continuation)
            // YouTube 只回了提示、没有视频：把提示显示出来，而不是一片空白。
            if page == 1, result.videos.isEmpty {
                let base = result.notice ?? "YouTube 这里暂时没有内容。"
                throw BiliError(
                    message: base + (browseID == "FEwhat_to_watch"
                        ? "\n\n（YouTube 在账号关闭“观看记录”时不提供首页推荐：可在 YouTube 开启观看记录，或先看看上面的话题。）"
                        : ""),
                    code: -1)
            }
            return FeedPage(items: result.videos.map { VideoCardItem(youtube: $0) }, noMore: result.continuation == nil)
        }
    }

    /// 首页“为你推荐”：先用 YouTube 的个人首页；YouTube 不给推荐（账号关闭了观看记录、未登录）时，
    /// 改用“种子视频的相关推荐”自己拼一个推荐流：种子是本机观看记录、喜欢的视频与订阅的最新视频。
    static func youtubeHome(loggedIn: Bool) -> FeedPresenter {
        let config = RecConfig.current(.youtube)
        let presenter = config.mode != .official
            ? youtubeTuned(config, loggedIn: loggedIn) : youtubeHomeOfficial(loggedIn: loggedIn)
        presenter.recommendPlatform = .youtube
        presenter.refine = { RecTuning.refine($0, platform: .youtube) }
        return presenter
    }

    /// 推荐调节打开时的首页：按设置的来源混排；强度不到 100 且已登录时穿插 YouTube 的个人首页。
    private static func youtubeTuned(_ config: RecConfig, loggedIn: Bool) -> FeedPresenter {
        let box = YouTubeContinuation()
        let mixers = MixerBox()
        return FeedPresenter { page, _ in
            if page == 1 {
                await box.set(nil)
                await mixers.set(YouTubeRecPlan.mixer(config))
            }
            var official: [VideoCardItem] = []
            if loggedIn, config.strength < 100 {
                let token = await box.token
                if page == 1 || token != nil {
                    let result = try? await YouTubeAPI.browse("FEwhat_to_watch", continuation: page == 1 ? nil : token)
                    await box.set(result?.continuation)
                    official = (result?.videos ?? []).map { VideoCardItem(youtube: $0) }
                }
            }
            guard let mixer = await mixers.mixer else {
                // 画像还是空的：没有可用的来源。
                if official.isEmpty {
                    throw BiliError(message: "还没有足够的观看记录来生成画像。\n\n看几个视频后再试，或在右上角“推荐调节”里换成预设频道 / 破除茧房。", code: -1)
                }
                let token = await box.token
                return FeedPage(items: official, noMore: token == nil)
            }
            let items = await mixer.page(official: official, strength: config.strength, size: 24)
            let exhausted = await mixer.exhausted
            return FeedPage(items: items, noMore: items.isEmpty || (official.isEmpty && exhausted))
        }
    }

    static func youtubeHomeOfficial(loggedIn: Bool) -> FeedPresenter {
        let box = YouTubeContinuation()
        let recommender = YouTubeRecommender()
        return FeedPresenter { page, _ in
            if page == 1 {
                await box.set(nil)
                await recommender.reset()
                let result = try? await YouTubeAPI.browse("FEwhat_to_watch")
                if let result, !result.videos.isEmpty {
                    await box.set(result.continuation)
                    return FeedPage(items: result.videos.map { VideoCardItem(youtube: $0) }, noMore: result.continuation == nil)
                }
                await recommender.prepare(loggedIn: loggedIn)
                let items = await recommender.nextPage()
                if items.isEmpty {
                    throw BiliError(
                        message: (result?.notice ?? "YouTube 这里暂时没有内容。")
                            + "\n\n（YouTube 在账号关闭“观看记录”时不提供首页推荐；看几个视频后这里会按你看过、喜欢和订阅的视频推荐。）",
                        code: -1)
                }
                return FeedPage(items: items, noMore: await recommender.exhausted)
            }
            if await recommender.active {
                return FeedPage(items: await recommender.nextPage(), noMore: await recommender.exhausted)
            }
            guard let token = await box.token else { return FeedPage(items: [], noMore: true) }
            let result = try await YouTubeAPI.browse("FEwhat_to_watch", continuation: token)
            await box.set(result.continuation)
            return FeedPage(items: result.videos.map { VideoCardItem(youtube: $0) }, noMore: result.continuation == nil)
        }
    }

    /// 分类页：综合排序时把几组搜索词的结果穿插成一个流，并打散相同频道；其余排序用第一组词的搜索。
    static func youtubeCategory(_ queries: [String], filter: YouTubeAPI.SearchFilter) -> FeedPresenter {
        guard filter == .relevance, queries.count > 1 else { return youtubeSearch(queries.first ?? "", filter: filter) }
        let box = MixerBox()
        let presenter = FeedPresenter { page, _ in
            if page == 1 {
                await box.set(FeedMixer(sources: queries.map { YouTubeRecPlan.search($0, label: "") }))
            }
            guard let mixer = await box.mixer else { return FeedPage(items: [], noMore: true) }
            let items = await mixer.take(24)
            let exhausted = await mixer.exhausted
            if page == 1, items.isEmpty { throw BiliError(message: "YouTube 这里暂时没有内容。", code: -1) }
            return FeedPage(items: items, noMore: items.isEmpty || exhausted)
        }
        presenter.refine = { RecTuning.diversify($0, cap: 2) }
        return presenter
    }

    static func youtubeSearch(_ query: String, filter: YouTubeAPI.SearchFilter = .relevance) -> FeedPresenter {
        let box = YouTubeContinuation()
        return FeedPresenter { page, _ in
            if page == 1 { await box.set(nil) }
            let result = try await YouTubeAPI.search(
                query, filter: filter, continuation: page == 1 ? nil : await box.token)
            await box.set(result.continuation)
            return FeedPage(items: result.videos.map { VideoCardItem(youtube: $0) }, noMore: result.continuation == nil)
        }
    }
}

/// 本机的 YouTube 观看记录（在 App 里打开过的视频，最新在前，最多 60 条）。
/// 只存视频编号，用作首页推荐的种子；YouTube 账号的观看记录不受影响。
enum YouTubeWatchHistory {
    private static let key = "youtube.watchHistory"

    static var ids: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ id: String) {
        var list = ids.filter { $0 != id }
        list.insert(id, at: 0)
        UserDefaults.standard.set(Array(list.prefix(60)), forKey: key)
    }
}

/// YouTube 不给首页推荐时的替代推荐：取种子视频（看过 → 喜欢 → 订阅，交替排列）的“相关推荐”，
/// 每页取 5 个种子并发请求，结果轮流穿插、去重，并去掉看过的视频。
private actor YouTubeRecommender {
    struct Seed {
        let id: String
        let reason: String
    }

    private var seeds: [Seed] = []
    private var cursor = 0
    private var seen: Set<String> = []
    private(set) var active = false

    /// 种子用完后接着是热门话题混排。
    var exhausted: Bool { cursor >= seeds.count && mixQueries.isEmpty }

    func reset() {
        seeds = []
        cursor = 0
        seen = []
        active = false
        mixQueries = ["music", "gaming", "technology", "news today", "anime", "sports highlights", "movie trailer", "travel vlog"]
    }

    func prepare(loggedIn: Bool) async {
        active = true
        let history = YouTubeWatchHistory.ids
        seen = Set(history)
        var watched = history.prefix(20).map { Seed(id: $0, reason: "看过的视频相关") }
        var liked: [Seed] = []
        var subscribed: [Seed] = []
        if loggedIn {
            async let likedResult = try? YouTubeAPI.browse("VLLL")
            async let subsResult = try? YouTubeAPI.browse("FEsubscriptions")
            let likedPage = await likedResult, subsPage = await subsResult
            liked = likedPage?.videos.prefix(15).map { Seed(id: $0.id, reason: "喜欢的视频相关") } ?? []
            subscribed = subsPage?.videos.filter { !$0.isLive }.prefix(15).map { Seed(id: $0.id, reason: "订阅频道相关") } ?? []
        }
        // 交替：看过、喜欢、订阅……
        var ordered: [Seed] = []
        var ids: Set<String> = []
        while !watched.isEmpty || !liked.isEmpty || !subscribed.isEmpty {
            for i in 0..<3 {
                let next: Seed? = switch i {
                case 0: watched.isEmpty ? nil : watched.removeFirst()
                case 1: liked.isEmpty ? nil : liked.removeFirst()
                default: subscribed.isEmpty ? nil : subscribed.removeFirst()
                }
                if let next, ids.insert(next.id).inserted { ordered.append(next) }
            }
        }
        seeds = ordered
    }

    /// 没有任何种子（未登录或登录过期，也没在 App 里看过）：几个热门话题的搜索结果穿插成一页。
    private var mixQueries = ["music", "gaming", "technology", "news today", "anime", "sports highlights", "movie trailer", "travel vlog"]

    private func topicMix() async -> [VideoCardItem] {
        let batch = Array(mixQueries.prefix(4))
        mixQueries.removeFirst(batch.count)
        let lists = await withTaskGroup(of: (Int, [YouTubeVideo]).self) { group in
            for (i, q) in batch.enumerated() {
                group.addTask { (i, (try? await YouTubeAPI.search(q))?.videos ?? []) }
            }
            var out = [[YouTubeVideo]](repeating: [], count: batch.count)
            for await (i, list) in group { out[i] = list }
            return out
        }
        var items: [VideoCardItem] = []
        var round = 0
        while lists.contains(where: { round < $0.count }) {
            for list in lists where round < list.count {
                if seen.insert(list[round].id).inserted { items.append(VideoCardItem(youtube: list[round])) }
            }
            round += 1
        }
        return items
    }

    func nextPage() async -> [VideoCardItem] {
        if cursor >= seeds.count { return mixQueries.isEmpty ? [] : await topicMix() }
        // 一页至少凑出一些内容（种子没有相关推荐时继续往后取）。
        var items: [VideoCardItem] = []
        while items.count < 12, cursor < seeds.count {
            let batch = Array(seeds[cursor..<min(cursor + 5, seeds.count)])
            cursor += batch.count
            let lists = await withTaskGroup(of: (Int, [YouTubeVideo]).self) { group in
                for (i, seed) in batch.enumerated() {
                    group.addTask { (i, (try? await YouTubeAPI.watchInfo(seed.id))?.related ?? []) }
                }
                var out = [[YouTubeVideo]](repeating: [], count: batch.count)
                for await (i, list) in group { out[i] = Array(list.prefix(12)) }
                return out
            }
            var round = 0
            while lists.contains(where: { round < $0.count }) {
                for (i, list) in lists.enumerated() where round < list.count {
                    let video = list[round]
                    guard seen.insert(video.id).inserted else { continue }
                    var item = VideoCardItem(youtube: video)
                    if !video.isLive { item.reason = batch[i].reason }
                    items.append(item)
                }
                round += 1
            }
        }
        return items
    }
}

extension VideoCardItem {
    init(youtube video: YouTubeVideo) {
        self.init(
            id: "youtube-\(video.id)", cover: URL(string: video.thumbnail), title: video.title,
            author: [video.channel, video.published].filter { !$0.isEmpty }.joined(separator: "·"),
            viewCount: video.views, danmakuCount: "", rightBottomBadge: video.isLive ? "直播" : video.duration,
            reason: video.isLive ? "直播中" : "", promotionMark: nil, target: .youtube(id: video.id))
        durationSeconds = video.isLive ? nil : Self.seconds(video.duration)
        authorName = video.channel
    }
}

extension FeedPresenter {
    /// YouTube 热点流：优先走官方 `FEtrending` 趋势页，若地区受限返回空则平滑降级为高热度话题聚合。
    static func youtubeTrending(language: String) -> FeedPresenter {
        FeedPresenter { page, _ in
            if page == 1, let trending = try? await YouTubeAPI.browse("FEtrending"), !trending.videos.isEmpty {
                let items = trending.videos.map { video -> VideoCardItem in
                    var card = VideoCardItem(youtube: video)
                    if card.reason.isEmpty { card.reason = "热点趋势" }
                    return card
                }
                return FeedPage(items: items, noMore: true)
            }
            let queries = YouTubeSectionView.ChartCategory.all.queries(language)
            let lists = await withTaskGroup(of: (Int, [YouTubeVideo]).self) { group in
                for (i, q) in queries.enumerated() {
                    group.addTask { (i, (try? await YouTubeAPI.search(q, filter: .uploadDate))?.videos ?? []) }
                }
                var out = [[YouTubeVideo]](repeating: [], count: queries.count)
                for await (i, list) in group { out[i] = list }
                return out
            }
            var seen = Set<String>()
            var items: [VideoCardItem] = []
            var round = 0
            while lists.contains(where: { round < $0.count }) {
                for list in lists where round < list.count {
                    let v = list[round]
                    guard seen.insert(v.id).inserted else { continue }
                    var card = VideoCardItem(youtube: v)
                    if card.reason.isEmpty { card.reason = "热点趋势" }
                    items.append(card)
                }
                round += 1
            }
            return FeedPage(items: items, noMore: true)
        }
    }

    /// YouTube 排行榜：按所选分区拉取高播放榜单并标注 TOP 排名。
    static func youtubeCharts(category: YouTubeSectionView.ChartCategory, language: String) -> FeedPresenter {
        FeedPresenter { _, _ in
            let queries = category.queries(language)
            let lists = await withTaskGroup(of: (Int, [YouTubeVideo]).self) { group in
                for (i, q) in queries.enumerated() {
                    group.addTask { (i, (try? await YouTubeAPI.search(q, filter: .viewCount))?.videos ?? []) }
                }
                var out = [[YouTubeVideo]](repeating: [], count: queries.count)
                for await (i, list) in group { out[i] = list }
                return out
            }
            var seen = Set<String>()
            var items: [VideoCardItem] = []
            var round = 0
            while lists.contains(where: { round < $0.count }), items.count < 40 {
                for list in lists where round < list.count && items.count < 40 {
                    let v = list[round]
                    guard !v.isLive, seen.insert(v.id).inserted else { continue }
                    var card = VideoCardItem(youtube: v)
                    card.reason = "TOP \(items.count + 1)"
                    items.append(card)
                }
                round += 1
            }
            return FeedPage(items: items, noMore: true)
        }
    }
}

