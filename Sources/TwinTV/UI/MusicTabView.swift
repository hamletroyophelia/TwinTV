import SwiftUI

/// 独立的双平台音乐页面（侧栏「音乐」栏目，`⌘7`）：
/// 聚合 B 站音乐区排行榜、YouTube 4K 音乐 MV、专属音乐搜索、播放队列与在线同步歌词检索；
/// 点击任意歌曲直接以「音乐模式 + 同步双语歌词」播放。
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
    @State private var sourceFilter: SourceFilter = .all
    @State private var biliMusic = FeedPresenter.oneShot { try await BiliAPI.getHotsRank(rid: 3) }
    @State private var ytMusic = FeedPresenter { page, _ in
        guard page == 1 else { return .init(items: [], noMore: true) }
        let res = try await YouTubeAPI.search("official music video")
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
        .onAppear {
            if bilibiliOn { biliMusic.loadIfNeeded() }
            if youtubeOn { ytMusic.loadIfNeeded() }
        }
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
                            .frame(width: 210)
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
        if !searchResults.isEmpty { return searchResults }
        let bili = bilibiliOn ? biliMusic.items : []
        let yt = youtubeOn ? ytMusic.items : []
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

    private var heroAccent: Color {
        sourceFilter == .youtube ? TwinTheme.youtube : TwinTheme.bilibili
    }

    private var featuredCoverURL: URL? {
        queue.items.first?.cover ?? combinedItems.first?.cover
    }

    private var discoverBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TwinSpacing.l) {
                // 顶部动态流光音乐横幅与来源切换
                let bannerShape = RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous)
                ZStack {
                    FluidAmbientBackground(
                        coverURL: featuredCoverURL,
                        accent: heroAccent,
                        isPlaying: true
                    )
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.36),
                            Color.black.opacity(0.56),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    HStack(spacing: TwinSpacing.m) {
                        if let coverURL = featuredCoverURL {
                            RemoteImage(url: coverURL, width: 140)
                                .scaledToFill()
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
                                .twinSpecularGlass(
                                    in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous),
                                    accent: heroAccent,
                                    onMedia: true
                                )
                        }
                        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                            Label("双台音乐空间", systemImage: "music.note.list")
                                .font(TwinFont.videoTitle)
                                .foregroundStyle(.white)
                            Text("点击任意曲目直接进入「听歌模式 · 同步双语歌词」，支持 B 站纯音频省流与本地 .lrc 导入")
                                .font(TwinFont.small)
                                .foregroundStyle(Color.white.opacity(0.78))
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            ForEach(SourceFilter.allCases) { f in
                                TwinChip(
                                    title: f.rawValue,
                                    selected: sourceFilter == f,
                                    accent: f == .youtube ? TwinTheme.youtube : TwinTheme.bilibili
                                ) {
                                    sourceFilter = f
                                }
                            }
                        }
                        Button {
                            if bilibiliOn { biliMusic.requestData(refresh: true) }
                            if youtubeOn { ytMusic.requestData(refresh: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(TwinFont.body)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.twinPress)
                        .twinSpecularGlass(in: Circle(), accent: heroAccent, onMedia: true)
                        .help("刷新音乐推荐")
                    }
                    .padding(TwinSpacing.l)
                }
                .clipShape(bannerShape)
                .twinSpecularGlass(in: bannerShape, accent: heroAccent, onMedia: true)
                .twinShadow(.card)

                if searching {
                    ProgressView("正在双平台检索歌曲…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, TwinSpacing.xl)
                } else if combinedItems.isEmpty {
                    TwinSkeletonGrid()
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: TwinSpacing.grid) {
                        ForEach(combinedItems) { item in
                            musicCard(item)
                        }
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
            Button("在音乐模式中播放", systemImage: "music.note") { onPlayMusic(item) }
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
                        Button("清空队列", role: .destructive) { queue.clear() }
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
                            RemoteImage(url: item.cover, width: 140)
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
                            Button {
                                queue.remove(id: item.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(TwinFont.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.plain)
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
                    ProgressView("正在搜索 LRCLIB 歌词库…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if lyricsHits.isEmpty {
                    TwinEmptyState(systemImage: "quote.bubble", message: "输入歌名检索开源 LRCLIB 同步与双语歌词")
                } else {
                    ScrollView {
                        VStack(spacing: TwinSpacing.s) {
                            ForEach(lyricsHits) { hit in
                                Button {
                                    Task {
                                        selectedLyricsDoc = await LyricsService.resolveLyrics(for: hit)
                                    }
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
            .frame(width: 340)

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
                    if let doc = selectedLyricsDoc, !doc.isEmpty {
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
                        TwinEmptyState(systemImage: "music.quarternote.3", message: "在左侧选择一首歌曲预览同步歌词")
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

    private func performMusicSearch() {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searching = true
        Task {
            var collected: [VideoCardItem] = []
            if bilibiliOn {
                if let res = try? await BiliAPI.search(keyword: q + " 音乐", type: "video", page: 1) {
                    collected += res.result.prefix(12).enumerated().map { VideoCardItem(search: $0.element, index: $0.offset) }
                }
            }
            if youtubeOn {
                if let res = try? await YouTubeAPI.search(q + " music") {
                    collected += res.videos.filter { !$0.isLive }.prefix(12).map { VideoCardItem(youtube: $0) }
                }
            }
            searchResults = collected
            searching = false
        }
    }

    private func performLyricsSearch() {
        let q = lyricsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchingLyrics = true
        Task {
            lyricsHits = await LyricsService.searchOnline(query: q)
            searchingLyrics = false
        }
    }
}
