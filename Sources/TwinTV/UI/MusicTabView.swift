import SwiftUI

/// 独立的双平台音乐页面（侧栏「音乐」栏目，`⌘7`）：
/// 哔哩哔哩使用听歌模式。YouTube 使用可见的官方视频播放器。
struct MusicTabView: View {
    enum Tab: String, CaseIterable, Hashable {
        case discover = "发现音乐"
        case queue = "音乐队列"
        case lyrics = "歌词库"

        var title: String { rawValue }
    }

    enum SourceFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case bilibili = "哔哩哔哩"
        case youtube = "YouTube"
        var id: String { rawValue }
    }

    let onPlayMusic: (VideoCardItem) -> Void
    @State private var tab: Tab = .discover
    @State private var account = YouTubeAccount.shared
    @State private var searchQuery = ""
    @State private var searchIssue: String?
    @State private var musicTask: Task<Void, Never>?
    @State private var lyricsTask: Task<Void, Never>?
    @State private var previewTask: Task<Void, Never>?
    @State private var searchedLyrics = false
    @State private var loadingPreview = false
    @State private var confirmClear = false
    @State private var sourceFilter: SourceFilter = .all
    @State private var biliMusic = FeedPresenter.oneShot { try await BiliAPI.getHotsRank(rid: 3) }
    @State private var ytMusic = FeedPresenter { page, _ in
        guard page == 1 else { return .init(items: [], noMore: true) }
        let language = await MainActor.run {
            YouTubeSectionView.resolvedLanguage(UserDefaults.standard.string(forKey: YouTubeSectionView.contentLanguageKey) ?? "auto")
        }
        let res = try await YouTubeAPI.charts(category: "10", language: language, continuation: nil)
        return .init(items: res.videos.filter { !$0.isLive }.map { VideoCardItem(youtube: $0) }, noMore: true)
    }
    @State private var searchText = ""
    @State private var searchResults: [VideoCardItem] = []
    @State private var searching = false
    @State private var lyricsQuery = ""
    @State private var lyricsHits: [LRCSearchHit] = []
    @State private var selectedLyricsDoc: LyricsDocument?
    @State private var searchingLyrics = false
    @State private var queue = PlayQueueStore.shared
    @State private var toasts = TwinToastState()
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 300), spacing: TwinSpacing.grid, alignment: .top)
    ]

    var body: some View {
        Group {
            switch tab {
            case .discover: discoverBody
            case .queue: queueBody
            case .lyrics: lyricsBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .twinToast(toasts)
        .task(id: "\(bilibiliOn)|\(youtubeOn)|\(account.sessionVersion)|\(AccountModel.shared.sessionVersion)") {
            clearSearch()
            searchText = ""
            lyricsQuery = ""
            sourceFilter = bilibiliOn && youtubeOn ? .all : (bilibiliOn ? .bilibili : .youtube)
            if bilibiliOn { biliMusic.loadIfNeeded() }
            else { biliMusic.cancel() }
            if youtubeOn && account.dataAvailable { ytMusic.requestData(refresh: true) }
            else { ytMusic.cancel() }
        }
        .onChange(of: sourceFilter) { if !searchQuery.isEmpty { performMusicSearch() } }
        .onChange(of: searchText) { if !searchQuery.isEmpty { clearSearch() } }
        .onChange(of: lyricsQuery) { resetLyrics() }
        .onDisappear {
            musicTask?.cancel()
            lyricsTask?.cancel()
            previewTask?.cancel()
        }
        .queueClearConfirmation($confirmClear, store: queue)
    }

    private var header: some View {
        PageHeader {
            TwinTabBar(tabs: Tab.allCases, selection: $tab, title: \.title)
        } trailing: {
            HStack(spacing: TwinSpacing.s) {
                if tab == .discover {
                    HStack(spacing: TwinSpacing.xs) {
                        Image(systemName: "magnifyingglass")
                            .font(TwinFont.small)
                            .foregroundStyle(.secondary)
                        TextField("搜索歌曲 / 歌手 / MV…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(TwinFont.body)
                            .frame(minWidth: 100, idealWidth: 210, maxWidth: 230)
                            .onSubmit { performMusicSearch() }
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                                searchResults = []
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(TwinFont.small)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, TwinSpacing.m)
                    .frame(height: 34)
                    .twinGlass(in: Capsule(), interactive: true)
                }
            }
        }
    }

    private var combinedItems: [VideoCardItem] {
        if !searchQuery.isEmpty { return searchResults }
        let bili = bilibiliOn ? biliMusic.items : []
        let yt = youtubeOn && account.dataAvailable ? ytMusic.items : []
        switch sourceFilter {
        case .bilibili: return bili
        case .youtube: return yt
        case .all:
            var out: [VideoCardItem] = []
            let maxLen = max(bili.count, yt.count)
            for i in 0..<maxLen {
                if i < bili.count { out.append(bili[i]) }
                if i < yt.count { out.append(yt[i]) }
            }
            return out
        }
    }

    private var featuredCoverURL: URL? { combinedItems.first?.cover }

    private var showBili: Bool { bilibiliOn && sourceFilter != .youtube }
    private var showYouTube: Bool { youtubeOn && sourceFilter != .bilibili }
    private var textForSource: String {
        if !showBili { return "YouTube 视频在官方播放器中打开" }
        if !showYouTube { return "播放时可导入本机 LRC 歌词" }
        return "哔哩哔哩听歌模式 · YouTube 视频播放"
    }

    private var musicHeader: some View {
        HStack(spacing: TwinSpacing.m) {
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                Label(searchQuery.isEmpty ? "音乐推荐" : "「\(searchQuery)」", systemImage: "music.note.list")
                    .font(TwinFont.sectionTitle).lineLimit(1)
                Text(textForSource).font(TwinFont.small).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if bilibiliOn && youtubeOn {
                ForEach(SourceFilter.allCases) { f in
                    TwinChip(title: f.rawValue, selected: sourceFilter == f,
                             accent: f == .youtube ? TwinTheme.youtube : TwinTheme.bilibili) {
                        sourceFilter = f
                    }
                }
            }
            TwinIconButton(systemImage: "arrow.clockwise", help: "刷新音乐列表") { refreshMusic() }
        }
        .padding(.vertical, TwinSpacing.s)
    }

    private var loading: Bool {
        if !searchQuery.isEmpty { return searching }
        return (showBili && biliMusic.state == .loading) || (showYouTube && account.dataAvailable && ytMusic.state == .loading)
    }

    private var issue: String? {
        if !searchQuery.isEmpty { return searchIssue }
        if showBili, case .error(let message) = biliMusic.state { return message }
        if showYouTube, account.dataAvailable, case .error(let message) = ytMusic.state { return message }
        return nil
    }

    private var discoverBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TwinSpacing.l) {
                musicHeader
                if showYouTube && !account.dataAvailable && (!showBili || !searchQuery.isEmpty) {
                    YouTubeAccessNotice(message: "连接 YouTube Data API 后可浏览和搜索音乐视频。", path: "music")
                }
                if let issue {
                    HStack {
                        Label(issue, systemImage: "exclamationmark.circle").font(TwinFont.small)
                        Spacer()
                        Button("重试") { refreshMusic() }
                    }.padding(TwinSpacing.m).twinSurface(radius: TwinRadius.card)
                }
                if combinedItems.isEmpty && loading {
                    ProgressView("正在加载音乐列表…").frame(maxWidth: .infinity).padding(.vertical, TwinSpacing.xl)
                } else if combinedItems.isEmpty && issue == nil && (showBili || account.dataAvailable) {
                    TwinEmptyState(systemImage: "music.note", message: searchQuery.isEmpty ? "暂无可用的音乐视频" : "没有匹配的音乐视频，请换个关键词。")
                        .padding(.vertical, TwinSpacing.xl)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: TwinSpacing.grid) {
                        ForEach(combinedItems) { item in musicCard(item) }
                    }
                }
            }
            .padding(.horizontal, TwinSpacing.page)
            .padding(.vertical, TwinSpacing.m)
        }
        .twinScrollEdge()
    }

    private func musicCard(_ item: VideoCardItem) -> some View {
        let isYT: Bool = {
            if case .youtube = item.target { return true }
            return false
        }()
        let accent = isYT ? TwinTheme.youtube : TwinTheme.bilibili
        return Button {
            onPlayMusic(item)
        } label: {
            VStack(alignment: .leading, spacing: TwinSpacing.s) {
                ZStack(alignment: .bottomTrailing) {
                    RemoteImage(url: item.cover, width: 340)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                    HStack(spacing: TwinSpacing.xs) {
                        Image(systemName: "music.note")
                            .font(.system(size: TwinFont.Size.tiny, weight: .bold))
                        Text(isYT ? "YT" : "B站")
                            .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .twinCapsule(.onMediaAccent(accent))
                    .padding(6)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(TwinFont.cardTitle)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                    Text(item.author)
                        .font(TwinFont.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.twinCard)
        .contextMenu {
            Button(isYT ? "播放 YouTube 视频" : "在音乐模式中播放", systemImage: isYT ? "play.rectangle" : "music.note") { onPlayMusic(item) }
            if let q = PlayQueueItem(card: item) {
                Button("加入音乐队列", systemImage: "text.badge.plus") {
                    queue.append(q)
                    toasts.show("已加入音乐队列")
                }
                Button("下一首播放", systemImage: "text.insert") {
                    queue.playNext(q)
                    toasts.show("已排到下一首播放")
                }
            }
        }
    }

    private var queueBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TwinSpacing.m) {
                HStack {
                    Text("音乐与视频播放队列（\(queue.items.count)）")
                        .font(TwinFont.sectionTitle)
                    Spacer()
                    if !queue.items.isEmpty {
                        Button("清空队列", role: .destructive) { confirmClear = true }
                            .controlSize(.small)
                    }
                }
                if queue.items.isEmpty {
                    TwinEmptyState(
                        systemImage: "music.note.list",
                        message: "队列还是空的，去「发现音乐」右键或点击曲目开始听歌吧"
                    )
                    .padding(.top, TwinSpacing.xl)
                } else {
                    ForEach(queue.items) { item in
                        HStack(spacing: TwinSpacing.m) {
                            RemoteImage(url: queue.isEnabled(item) ? item.cover : nil, width: 140)
                                .frame(width: 84, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.small, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(TwinFont.body).lineLimit(1)
                                Text("\(item.platformLabel) · \(item.author)")
                                    .font(TwinFont.meta).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button {
                                onPlayMusic(item.cardItem)
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(TwinFont.small)
                                    .frame(width: 30, height: 30)
                                    .twinCapsule(.tinted(item.isYouTube ? TwinTheme.youtube : TwinTheme.bilibili))
                            }
                            .buttonStyle(.twinPress)
                            .twinIconLabel(queue.isEnabled(item) ? "播放" : "平台已关闭")
                            .disabled(!queue.isEnabled(item))
                            Button {
                                queue.remove(id: item.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(TwinFont.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.plain)
                            .twinIconLabel("从清单移除")
                        }
                        .padding(TwinSpacing.sPlus)
                        .twinSurface(radius: TwinRadius.card, border: false)
                    }
                }
            }
            .padding(.horizontal, TwinSpacing.page)
            .padding(.vertical, TwinSpacing.m)
        }
    }

    private var lyricsBody: some View {
        HStack(spacing: TwinSpacing.l) {
            VStack(alignment: .leading, spacing: TwinSpacing.m) {
                HStack(spacing: TwinSpacing.s) {
                    TextField("输入歌名或歌手搜索同步歌词…", text: $lyricsQuery)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { performLyricsSearch() }
                    Button("搜索") { performLyricsSearch() }
                        .buttonStyle(.borderedProminent)
                        .tint(TwinTheme.bilibili)
                        .disabled(searchingLyrics || lyricsQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if searchingLyrics {
                    ProgressView("正在搜索歌词…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if lyricsHits.isEmpty {
                    TwinEmptyState(systemImage: "quote.bubble", message: searchedLyrics ? "暂未找到歌词，请检查网络或更换关键词。" : "输入歌名或歌手，检索同步歌词。")
                } else {
                    ScrollView {
                        VStack(spacing: TwinSpacing.s) {
                            ForEach(lyricsHits) { hit in
                                Button {
                                    previewLyrics(hit)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(hit.trackName).font(TwinFont.body).lineLimit(1)
                                            Text("\(hit.artistName) · \(TwinFormat.sec2Time(Int(hit.duration)))")
                                                .font(TwinFont.meta).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Text(hit.provider.rawValue).font(.system(size: TwinFont.Size.micro, weight: .semibold))
                                            .padding(.horizontal, 6).frame(height: 18)
                                            .twinCapsule(.tinted(TwinTheme.bilibili))
                                    }
                                    .padding(TwinSpacing.sPlus)
                                    .twinSurface(radius: TwinRadius.cover, border: false)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .frame(minWidth: 245, idealWidth: 312, maxWidth: 340)

            let previewShape = RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous)
            let hasLyricsDoc = selectedLyricsDoc.map { !$0.isEmpty } ?? false
            ZStack {
                if hasLyricsDoc {
                    FluidAmbientBackground(
                        coverURL: featuredCoverURL,
                        accent: TwinTheme.bilibili,
                        isPlaying: false
                    )
                    LinearGradient(
                        colors: [Color.black.opacity(0.45), Color.black.opacity(0.68)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

                VStack(alignment: .leading, spacing: TwinSpacing.m) {
                    if loadingPreview {
                        ProgressView("正在加载歌词…")
                    } else if let doc = selectedLyricsDoc, !doc.isEmpty {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(doc.title.isEmpty ? "歌词预览" : doc.title)
                                    .font(TwinFont.sectionTitle)
                                    .foregroundStyle(.white)
                                if !doc.artist.isEmpty {
                                    Text(doc.artist)
                                        .font(TwinFont.meta)
                                        .foregroundStyle(Color.white.opacity(0.72))
                                }
                            }
                            Spacer()
                            Text(doc.isSynced ? "已含时间轴（\(doc.lines.count) 行）" : "纯文本歌词")
                                .font(TwinFont.meta)
                                .foregroundStyle(Color.white.opacity(0.78))
                                .padding(.horizontal, TwinSpacing.s)
                                .frame(height: 22)
                                .twinCapsule(.onMedia)
                        }
                        Divider().overlay(Color.white.opacity(0.14))
                        ScrollView(showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: TwinSpacing.s) {
                                Spacer().frame(height: TwinSpacing.s)
                                ForEach(doc.lines) { line in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(alignment: .firstTextBaseline, spacing: TwinSpacing.s) {
                                            if doc.isSynced {
                                                Text(TwinFormat.sec2Time(Int(line.time)))
                                                    .font(.system(size: TwinFont.Size.caption, design: .monospaced))
                                                    .foregroundStyle(Color.white.opacity(0.55))
                                                    .frame(width: 44, alignment: .leading)
                                            }
                                            Text(line.text)
                                                .font(TwinFont.body)
                                                .foregroundStyle(.white)
                                        }
                                        if let trans = line.translation, !trans.isEmpty {
                                            Text(trans)
                                                .font(TwinFont.small)
                                                .foregroundStyle(Color.white.opacity(0.70))
                                                .padding(.leading, doc.isSynced ? 52 : 0)
                                        }
                                    }
                                    .padding(.horizontal, TwinSpacing.s)
                                    .padding(.vertical, TwinSpacing.xs)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .twinHoverPill(accent: TwinTheme.bilibili, onMedia: true)
                                }
                                Spacer().frame(height: TwinSpacing.l)
                            }
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.06),
                                    .init(color: .black, location: 0.90),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    } else {
                        TwinEmptyState(systemImage: "music.quarternote.3", message: selectedLyricsDoc == nil ? "选择左侧的歌曲预览歌词" : "这条结果没有可显示的歌词，请选择其他来源。")
                    }
                }
                .padding(TwinSpacing.l)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(previewShape)
            .twinSpecularGlass(in: previewShape, accent: hasLyricsDoc ? TwinTheme.bilibili : nil, onMedia: hasLyricsDoc)
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.vertical, TwinSpacing.m)
    }

    private func clearSearch() {
        musicTask?.cancel()
        musicTask = nil
        searching = false
        searchIssue = nil
        searchResults = []
        searchQuery = ""
    }

    private func refreshMusic() {
        if !searchQuery.isEmpty {
            performMusicSearch()
        } else {
            if showBili { biliMusic.requestData(refresh: true) }
            if showYouTube && account.dataAvailable { ytMusic.requestData(refresh: true) }
        }
    }

    private func performMusicSearch() {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        clearSearch()
        guard !q.isEmpty else { return }
        searchQuery = q
        let bili = showBili
        let yt = showYouTube && account.dataAvailable
        guard bili || yt else { return }
        searching = true
        musicTask = Task {
            var collected = [VideoCardItem]()
            var problems = [String]()
            if bili {
                do {
                    let res = try await BiliAPI.search(keyword: q + " 音乐", type: "video", page: 1)
                    collected += res.result.prefix(12).enumerated().map { VideoCardItem(search: $0.element, index: $0.offset) }
                } catch {
                    if !error.isCancellation { problems.append("哔哩哔哩暂时不可用") }
                }
            }
            guard !Task.isCancelled else { return }
            if yt {
                do {
                    let res = try await YouTubeAPI.search(q + " music")
                    collected += res.videos.filter { !$0.isLive }.prefix(12).map { VideoCardItem(youtube: $0) }
                } catch {
                    if !error.isCancellation { problems.append(error.twinUserMessage) }
                }
            }
            guard !Task.isCancelled, searchQuery == q else { return }
            searchResults = collected
            searchIssue = problems.isEmpty ? nil : problems.joined(separator: " · ")
            searching = false
        }
    }

    private func resetLyrics() {
        lyricsTask?.cancel()
        previewTask?.cancel()
        searchingLyrics = false
        loadingPreview = false
        searchedLyrics = false
        lyricsHits = []
        selectedLyricsDoc = nil
    }

    private func performLyricsSearch() {
        let q = lyricsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        resetLyrics()
        guard !q.isEmpty else { return }
        searchingLyrics = true
        lyricsTask = Task {
            let matches = await LyricsService.searchOnline(query: q)
            guard !Task.isCancelled else { return }
            lyricsHits = matches
            searchingLyrics = false
            searchedLyrics = true
        }
    }

    private func previewLyrics(_ hit: LRCSearchHit) {
        previewTask?.cancel()
        selectedLyricsDoc = nil
        loadingPreview = true
        previewTask = Task {
            let doc = await LyricsService.resolveLyrics(for: hit)
            guard !Task.isCancelled else { return }
            selectedLyricsDoc = doc
            loadingPreview = false
        }
    }
}
