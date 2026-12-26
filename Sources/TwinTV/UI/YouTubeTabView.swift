import SwiftUI

/// YouTube 的一级页面（首页 / 订阅 / 媒体库），与哔哩哔哩的页面用同一套网格、卡片、刷新与分页
/// （`VideoGridView` + `FeedPresenter`），只是数据来源不同，操作方式完全一致。
struct YouTubeSectionView: View {
    enum Page: Hashable {
        case home, subscriptions, library
    }

    /// 内置分类按内容语言选择关键词，首页默认展示公开频道与本机关注。
    enum Topic: String, CaseIterable, Hashable {
        case forYou = "频道精选", live = "直播", music = "音乐", gaming = "游戏", tech = "科技", knowledge = "知识",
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

    enum Library: String, CaseIterable, Hashable {
        case history = "观看记录", later = "稍后观看", saved = "本机收藏", liked = "我的点赞"
        var title: String { rawValue }
        var browseID: String {
            switch self {
            case .history: YouTubeLibrary.ListKind.watched.rawValue
            case .later: YouTubeLibrary.ListKind.later.rawValue
            case .saved: YouTubeLibrary.ListKind.star.rawValue
            case .liked: YouTubeAPI.likedID
            }
        }
        var path: String {
            switch self {
            case .history: "feed/history"
            case .later: "playlist?list=WL"
            case .saved: "feed/playlists"
            case .liked: "playlist?list=LL"
            }
        }
    }

    enum SubTab: String, CaseIterable, Hashable {
        case local = "本机关注", online = "账号订阅"
        var title: String { rawValue }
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

    static let chartsID = "system:charts"

    let page: Page
    let onSelect: (VideoCardItem) -> Void
    @State private var account = YouTubeAccount.shared
    @State private var confirmLogout = false
    @Environment(\.openSettings) private var openSettings
    /// 首页选中的分类。
    @State private var selectedID = YouTubeCategoryStore.forYouID
    @State private var categories = YouTubeCategoryStore.shared
    @State private var managing = false
    @State private var subTab: SubTab = .local
    @State private var local = YouTubeLibrary.shared
    @State private var newChannel = ""
    @State private var invalidChannel = false
    @State private var addingChannel = false
    @State private var confirmHistory = false
    @Environment(\.openYouTubeChannel) private var openChannel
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
        VStack(spacing: 0) {
            header
            if account.sessionExpired, page == .home { expiredBanner }
            contextualActions
            if !submitted.isEmpty {
                grid
            } else if page == .subscriptions, subTab == .online, !loggedIn {
                YouTubeAccessNotice(message: "连接 Google 账号后，可在这里查看你的订阅频道更新。", path: "feed/subscriptions")
            } else if page == .subscriptions, subTab == .local, local.ids(.channels).isEmpty {
                VStack(spacing: TwinSpacing.m) {
                    Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 36)).foregroundStyle(TwinTheme.youtubeText)
                    Text("关注喜欢的频道").font(TwinFont.videoTitle)
                    Text("在频道主页点「本机关注」，或添加频道网址。仅保存在这台 Mac 上。")
                        .font(TwinFont.body).foregroundStyle(.secondary)
                    featured
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if page == .library, library == .liked, !loggedIn {
                YouTubeAccessNotice(message: "连接 Google 账号后，可在这里查看你点赞的视频。", path: library.path)
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: feedKey) { rebuildFeed() }
        .onDisappear { feed?.cancel() }
        .onChange(of: account.sessionVersion) { _, _ in
            selectedID = YouTubeCategoryStore.forYouID
            searchFilter = account.dataAvailable ? .relevance : .uploadDate
        }
        .onAppear {
            if !account.dataAvailable { searchFilter = .uploadDate }
            if page == .home { categories.refreshOrder() }
        }
        .onChange(of: categories.visible) { _, list in
            if !isSystemChip, !list.contains(where: { $0.id == selectedID }) { selectedID = YouTubeCategoryStore.forYouID }
        }
        .confirmationDialog("清除本机观看记录？", isPresented: $confirmHistory) {
            Button("清除记录", role: .destructive) { local.clearHistory() }
        } message: { Text("只清除当前身份在此 Mac 上的观看列表，保留续播位置和收藏。") }
    }

    @ViewBuilder private var grid: some View {
        if let feed { VideoGridView(presenter: feed, onSelect: onSelect).id(ObjectIdentifier(feed)) }
        else { TwinSkeletonGrid() }
    }

    private var featured: some View {
        HStack(spacing: TwinSpacing.s) {
            ForEach(YouTubePublicFeed.featured) { channel in
                TwinChip(title: channel.title, selected: false, accent: TwinTheme.youtube) {
                    openChannel(.init(id: channel.id, name: channel.title))
                }
                .help("进入 \(channel.title) 频道")
            }
        }.fixedSize()
    }

    @ViewBuilder private var contextualActions: some View {
        if !submitted.isEmpty, !account.dataAvailable {
            HStack {
                Text("搜索范围为本机关注和公开频道。")
                Spacer()
                YouTubeSearchLink(query: submitted)
            }.font(TwinFont.small).foregroundStyle(.secondary).padding(.horizontal, TwinSpacing.page)
        } else if submitted.isEmpty {
            switch page {
            case .home where !account.dataAvailable:
                HStack(spacing: TwinSpacing.s) {
                    ScrollView(.horizontal, showsIndicators: false) { featured }
                    Button { openAccounts() } label: {
                        Label("启用全站搜索", systemImage: "magnifyingglass.badge.plus").font(TwinFont.label)
                    }
                    .buttonStyle(.link).fixedSize()
                }.padding(.horizontal, TwinSpacing.page).padding(.vertical, TwinSpacing.xs)
            case .subscriptions:
                HStack(spacing: TwinSpacing.sPlus) {
                    if subTab == .local {
                        Button { addingChannel = true } label: { Label("添加频道", systemImage: "plus") }
                            .popover(isPresented: $addingChannel) { channelForm }
                        if !local.ids(.channels).isEmpty {
                            Menu("已关注 \(local.ids(.channels).count) 个频道") {
                                ForEach(local.ids(.channels), id: \.self) { id in
                                    let label = local.channelName(id) ?? feed?.items.first(where: { $0.channelID == id })?.authorName
                                    Button(label ?? id) {
                                        openChannel(.init(id: id, name: label ?? ""))
                                    }
                                }
                            }.fixedSize()
                        }
                    } else {
                        Text("按订阅频道展示最新公开投稿").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link("在 YouTube 查看订阅", destination: URL(string: "https://www.youtube.com/feed/subscriptions")!)
                }.font(TwinFont.small).padding(.horizontal, TwinSpacing.page).padding(.bottom, TwinSpacing.xs)
            case .library:
                HStack {
                    Text(library == .liked ? "来自已授权的 Google 账号" : "仅此 Mac · \(loggedIn ? "当前账号" : "访客")")
                        .foregroundStyle(.secondary)
                    if library == .history, !local.ids(.watched).isEmpty {
                        Button("清除…") { confirmHistory = true }.buttonStyle(.link)
                    }
                    Spacer()
                    Link("在 YouTube 打开", destination: URL(string: "https://www.youtube.com/" + library.path)!)
                }.font(TwinFont.small).padding(.horizontal, TwinSpacing.page).padding(.bottom, TwinSpacing.xs)
            default: EmptyView()
            }
        }
    }

    private var channelForm: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            Text("添加公开频道").font(TwinFont.sectionTitle)
            TextField("频道网址或 UC 开头的频道 ID", text: $newChannel)
                .textFieldStyle(.roundedBorder).onSubmit(addChannel)
            if invalidChannel { Text("请输入 youtube.com/channel/UC… 格式的网址。").foregroundStyle(.secondary) }
            HStack {
                Button("取消") { addingChannel = false }
                Spacer()
                Button("本机关注", action: addChannel).buttonStyle(.borderedProminent)
            }
        }.padding(TwinSpacing.l).frame(width: 340)
    }

    private func addChannel() {
        guard let id = YouTubeAPI.channelID(newChannel) else { invalidChannel = true; return }
        local.set(id, in: .channels, enabled: true)
        Task { await YouTubeAPI.invalidateChannelInfoCache(channelID: id) }
        invalidChannel = false
        addingChannel = false
        newChannel = ""
    }

    private func openAccounts() {
        UserDefaults.standard.set("accounts", forKey: "settings.category")
        openSettings()
    }

    private var loggedIn: Bool { account.isLoggedIn }
    private var libraryTabs: [Library] { Library.allCases }

    private var feedKey: String {
        "\(subTab.rawValue)|\(page == .library ? local.revision : local.channelRevision)|\(page)|\(selectedID)|\(library.rawValue)|\(submitted)|\(searchFilter.rawValue)|\(account.sessionVersion)"
            + "|\(current?.queries.joined(separator: ",") ?? "")|\(topicSort.rawValue)|\(chartCategory.rawValue)|\(contentLanguage)"
            + (page == .home && isForYou ? "|\(recMode)|\(recPreset)|\(recPeriod)|\(recStrength)|\(smartRank)|\(antiClickbait)|\(durationPref)|\(watchTimeWeight)|\(watchCountWeight)" : "")
    }

    private func rebuildFeed() {
        feed?.cancel()
        if !submitted.isEmpty {
            feed = .youtubeSearch(submitted, filter: searchFilter)
            return
        }
        switch page {
        case .home:
            let language = Self.resolvedLanguage(contentLanguage)
            if selectedID == Self.chartsID {
                feed = .youtubeCharts(category: chartCategory, language: language)
            } else if let category = current {
                if category.topic == .live {
                    feed = .youtubeSearch(Topic.live.queries(language).first ?? "live", filter: .live)
                } else {
                    // 内置分类按内容语言取词；自定义分类与常看频道用自己的关键词。
                    feed = .youtubeCategory(category.topic?.queries(language) ?? category.queries, filter: topicSort)
                }
            } else {
                feed = .youtubeHome(dataAvailable: account.dataAvailable)
            }
        case .subscriptions:
            feed = .youtubeBrowse(subTab == .online ? YouTubeAPI.subscriptionsID : YouTubeAPI.localChannelsID)
        case .library:
            feed = .youtubeBrowse(library.browseID)
        }
    }

    private var header: some View {
        PageHeader {
            if !submitted.isEmpty {
                HStack(spacing: TwinSpacing.s) {
                    TwinBackButton { submitted = ""; query = ""; searchFilter = account.dataAvailable ? .relevance : .uploadDate }
                    Text("搜索：\(submitted)").font(TwinFont.sectionTitle).lineLimit(1)
                    if page == .home && account.dataAvailable {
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
                        systemImage: "line.3.horizontal.decrease", options: YouTubeAPI.SearchFilter.available(data: account.dataAvailable),
                        selection: $searchFilter, title: \.title)
                }
            } else {
                switch page {
                case .home where !account.dataAvailable:
                    Text("公开频道").font(TwinFont.sectionTitle).accessibilityAddTraits(.isHeader)
                case .home:
                    // 话题条：图标 + 文字的胶囊；放不下时横向滚动，两端留出边距，选中的胶囊不会被裁掉。
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            TwinChip(
                                title: Topic.forYou.title, systemImage: Topic.forYou.icon, selected: isForYou,
                                accent: TwinTheme.youtube
                            ) { withAnimation(TwinMotion.quick) { selectedID = YouTubeCategoryStore.forYouID } }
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
                    TextField(account.dataAvailable ? "搜索 YouTube" : "搜频道内容或粘贴链接", text: $query)
                        .textFieldStyle(.plain)
                        .font(TwinFont.body)
                        .onSubmit {
                            if let match = LinkRouter.parse(query), case .youtube = match.target { onSelect(match.cardItem) }
                            else if let id = YouTubeAPI.channelID(query) { openChannel(.init(id: id)) }
                            else { submitted = query.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, TwinSpacing.mPlus)
                .frame(minWidth: 165, idealWidth: 220, maxWidth: 232, minHeight: 36)
                .twinGlass(in: Capsule(), interactive: true)
                if page == .home, submitted.isEmpty, account.dataAvailable {
                    if isForYou {
                        RecommendTunerButton(platform: .youtube)
                    } else if selectedID == Self.chartsID {
                        TwinFilterMenu(
                            systemImage: "trophy", options: ChartCategory.allCases,
                            selection: $chartCategory, title: \.title)
                    } else if current?.topic != .live {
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
    private var isSystemChip: Bool { isForYou || selectedID == Self.chartsID }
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

    /// 账号菜单：用户配置始终由「账号」页管理。
    private var accountButton: some View {
        Menu {
            if loggedIn {
                Text("已登录 YouTube")
                Divider()
                Button("退出登录…", role: .destructive) { confirmLogout = true }
            } else {
                Button("连接 Google 账号…") { openAccounts() }
                Button("配置 YouTube Data API…") { openAccounts() }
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
            Text("断开本机连接并请求 Google 撤销授权。")
        }
    }

    /// 登录过期时允许继续查看公开内容。
    private var expiredBanner: some View {
        HStack(spacing: TwinSpacing.sPlus) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(TwinTheme.youtubeText)
            Text("Google 授权已过期。可继续浏览公开频道，重新连接后可查看订阅和点赞。")
                .font(TwinFont.meta).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 8)
            Button("重新连接…") { openAccounts() }
                .buttonStyle(.borderedProminent).tint(TwinTheme.youtube).controlSize(.small)
        }
        .padding(.horizontal, TwinSpacing.mPlus).padding(.vertical, TwinSpacing.sPlus)
        .background(TwinTheme.youtube.opacity(0.08), in: RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
        .padding(.horizontal, 20).padding(.bottom, TwinSpacing.s)
    }

}

extension FeedPresenter.FeedPage {
    init(youtube page: YouTubePage) {
        self.init(items: page.videos.map { VideoCardItem(youtube: $0) },
                  noMore: page.continuation == nil, next: .init(token: page.continuation),
                  notice: page.notice, emptyMessage: page.emptyMessage)
    }
}

extension FeedPresenter {
    static func youtubeBrowse(_ browseID: String, params: String? = nil) -> FeedPresenter {
        FeedPresenter(unfiltered: true) { page, refresh, cursor in
            let result = try await YouTubeAPI.browse(browseID, params: page == 1 ? params : nil,
                                                     continuation: cursor.token, refresh: refresh)
            return FeedPage(youtube: result)
        }
    }

    static func youtubeHome(dataAvailable: Bool) -> FeedPresenter {
        let config = RecConfig.current(.youtube)
        let presenter: FeedPresenter
        if dataAvailable, config.mode != .official {
            presenter = youtubeTuned(config)
        } else {
            presenter = FeedPresenter { _, refresh, cursor in
                let result = try await YouTubeAPI.publicHome(continuation: cursor.token, refresh: refresh)
                return FeedPage(youtube: result)
            }
        }
        presenter.recommendPlatform = .youtube
        presenter.refine = { RecTuning.refine($0, platform: .youtube) }
        return presenter
    }

    /// 用户设置的本机推荐，与公开频道混排。
    private static func youtubeTuned(_ config: RecConfig) -> FeedPresenter {
        let mixers = MixerBox()
        return FeedPresenter { page, refresh, cursor in
            if page == 1 {
                let mixer = await YouTubeRecPlan.mixer(config)
                try Task.checkCancellation()
                await mixers.set(mixer)
            }
            let mixer = await mixers.mixer
            var source = FeedPage(items: [], noMore: true)
            if (mixer == nil || config.strength < 100), (page == 1 || cursor.token != nil) {
                let batch = try await YouTubeAPI.publicHome(continuation: cursor.token, refresh: refresh)
                source = FeedPage(youtube: batch)
            }
            guard let mixer else {
                source.notice = "还没有足够的观看记录，先展示公开频道。"
                return source
            }
            try Task.checkCancellation()
            let items = await mixer.page(official: source.items, strength: config.strength, size: 24)
            let exhausted = await mixer.exhausted
            source.items = items
            source.noMore = source.noMore && (items.isEmpty || exhausted)
            return source
        }
    }

    /// 每页只使用一个搜索请求，避免在用户打开一个话题时耗尽项目配额。
    static func youtubeCategory(_ queries: [String], filter: YouTubeAPI.SearchFilter) -> FeedPresenter {
        youtubeSearch(queries.first ?? "", filter: filter)
    }

    static func youtubeSearch(_ query: String, filter: YouTubeAPI.SearchFilter = .relevance) -> FeedPresenter {
        FeedPresenter { _, refresh, cursor in
            let result = try await YouTubeAPI.search(query, filter: filter, continuation: cursor.token, refresh: refresh)
            return FeedPage(youtube: result)
        }
    }
}

extension VideoCardItem {
    init(youtube video: YouTubeVideo) {
        self.init(
            id: "youtube-\(video.id)", cover: URL(string: video.thumbnail), title: video.title,
            author: [video.channel, video.published].filter { !$0.isEmpty }.joined(separator: " · "),
            viewCount: video.views, danmakuCount: "", rightBottomBadge: video.isLive ? "直播" : video.duration,
            reason: video.isLive ? "直播中" : "", promotionMark: nil, target: .youtube(id: video.id))
        durationSeconds = video.isLive ? nil : Self.seconds(video.duration)
        authorName = video.channel
        channelID = video.channelID
    }
}

extension FeedPresenter {
    static func youtubeCharts(category: YouTubeSectionView.ChartCategory, language: String) -> FeedPresenter {
        let code: String? = switch category {
        case .all: nil
        case .gaming: "20"
        case .knowledge: "27"
        case .movies: "1"
        case .music: "10"
        case .tech: "28"
        }
        return FeedPresenter { _, _, cursor in
            let result = try await YouTubeAPI.charts(category: code, language: language, continuation: cursor.token)
            return FeedPage(youtube: result)
        }
    }
}

struct YouTubeSearchLink: View {
    let query: String
    var body: some View {
        if let url = Self.url(for: query) { Link("在 YouTube 搜索全站", destination: url) }
    }
    static func url(for query: String) -> URL? {
        var parts = URLComponents(string: "https://www.youtube.com/results")
        parts?.queryItems = [.init(name: "search_query", value: query)]
        return parts?.url
    }
}

struct YouTubeAccessNotice: View {
    let message: String
    let path: String
    var offersSetup = true
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: TwinSpacing.m) {
            Image(systemName: "play.rectangle").font(.system(size: 34)).foregroundStyle(TwinTheme.youtubeText)
            Text(message).font(TwinFont.body).multilineTextAlignment(.center)
            HStack(spacing: TwinSpacing.m) {
                if offersSetup {
                    Button("连接 YouTube…") {
                        UserDefaults.standard.set("accounts", forKey: "settings.category")
                        openSettings()
                    }
                }
                if let url = URL(string: "https://www.youtube.com/" + path) {
                    Link(destination: url) { Label("在 YouTube 打开", systemImage: "arrow.up.right.square") }
                }
            }
        }.padding(TwinSpacing.l).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
