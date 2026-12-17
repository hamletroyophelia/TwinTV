import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 跨平台音乐模式视图（B 站与 YouTube 共用）：
/// 左侧为封面、播放进度与音频控制，右侧为实时滚动同步双语歌词（支持点击跳转、微调偏移、在线搜词与导入本地 LRC）。
struct MusicModeView: View {
    let title: String
    let artist: String
    let coverURL: URL?
    let accent: Color
    let platformLabel: String
    let isPlaying: Bool
    let currentTime: Double
    let duration: Double
    let volume: Double
    let isMuted: Bool
    let subtitleTracks: [SubtitleTrack]
    let externalBilingualDoc: LyricsDocument?
    let audioOnly: Bool?
    let onTogglePlay: () -> Void
    let onSeek: (Double) -> Void
    let onPrev: (() -> Void)?
    let onNext: (() -> Void)?
    let onSetVolume: (Double) -> Void
    let onToggleMute: () -> Void
    let onToggleAudioOnly: ((Bool) -> Void)?
    let onClose: () -> Void

    @State private var document = LyricsDocument()
    @State private var loadingLyrics = false
    @State private var displayMode: LyricDisplayMode = .bilingual
    @State private var timeOffset: Double = 0
    @State private var showSearch = false
    @State private var searchQuery = ""
    @State private var searchHits: [LRCSearchHit] = []
    @State private var searching = false
    @State private var isDragging = false
    @State private var dragFraction = 0.0

    private var activeIndex: Int? {
        document.activeLineIndex(at: currentTime, offset: timeOffset)
    }

    var body: some View {
        ZStack {
            ambientBackground
            VStack(spacing: 0) {
                topBar
                HStack(spacing: TwinSpacing.xl) {
                    leftPlayerColumn
                        .frame(width: 340)
                    rightLyricsColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, TwinSpacing.xl)
                .padding(.bottom, TwinSpacing.xl)
            }
        }
        .foregroundStyle(.white)
        .task(id: "\(title)|\(subtitleTracks.count)|\(externalBilingualDoc?.lines.count ?? 0)") {
            await loadBestLyrics()
        }
    }

    private var ambientBackground: some View {
        ZStack {
            Color.black
            if let coverURL {
                GeometryReader { geo in
                    RemoteImage(url: coverURL, width: 640)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 64)
                        .saturation(1.25)
                        .opacity(0.45)
                        .clipped()
                }
            }
            LinearGradient(
                colors: [Color.black.opacity(0.55), Color.black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: TwinSpacing.m) {
            Button(action: onClose) {
                HStack(spacing: TwinSpacing.xs) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                    Text("返回视频")
                        .font(TwinFont.small)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, TwinSpacing.m)
                .frame(height: 30)
                .twinCapsule(.onMedia)
            }
            .buttonStyle(.twinPress)
            .keyboardShortcut(.escape, modifiers: [])

            HStack(spacing: TwinSpacing.xs) {
                Image(systemName: "music.note")
                    .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                Text("音乐模式 · \(platformLabel)")
                    .font(TwinFont.meta)
            }
            .foregroundStyle(TwinTheme.playerSecondaryText)

            Spacer()

            if let audioOnly, let onToggleAudioOnly {
                Button {
                    onToggleAudioOnly(!audioOnly)
                } label: {
                    HStack(spacing: TwinSpacing.xs) {
                        Image(systemName: audioOnly ? "headphones.circle.fill" : "headphones")
                            .font(.system(size: TwinFont.Size.small, weight: .semibold))
                        Text(audioOnly ? "纯音频省流中" : "纯音频省流")
                            .font(TwinFont.meta)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, TwinSpacing.sPlus)
                    .frame(height: 28)
                    .twinCapsule(audioOnly ? .onMediaAccent(accent) : .onMedia)
                }
                .buttonStyle(.twinPress)
            }
        }
        .padding(.horizontal, TwinSpacing.xl)
        .padding(.top, TwinSpacing.xl)
        .padding(.bottom, TwinSpacing.m)
    }

    private var leftPlayerColumn: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.l) {
            Spacer(minLength: 0)

            // 专辑封面卡片
            ZStack {
                RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                if let coverURL {
                    RemoteImage(url: coverURL, width: 680)
                        .scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 56))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .frame(width: 300, height: 300)
            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
            .scaleEffect(isPlaying ? 1.0 : 0.94)
            .animation(TwinMotion.quick, value: isPlaying)
            .twinShadow(.floating)
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                Text(title.isEmpty ? "正在播放" : title)
                    .font(.system(size: TwinFont.Size.large, weight: .bold))
                    .lineLimit(2)
                Text(artist.isEmpty ? platformLabel : artist)
                    .font(TwinFont.body)
                    .foregroundStyle(TwinTheme.playerSecondaryText)
                    .lineLimit(1)
            }

            // 进度条
            VStack(spacing: TwinSpacing.xs) {
                Slider(
                    value: Binding(
                        get: { isDragging ? dragFraction : (duration > 0 ? min(1, max(0, currentTime / duration)) : 0) },
                        set: { dragFraction = $0 }
                    ),
                    in: 0...1
                ) { editing in
                    isDragging = editing
                    if !editing, duration > 0 {
                        onSeek(dragFraction * duration)
                    }
                }
                .tint(.white)
                HStack {
                    Text(TwinFormat.sec2Time(Int(isDragging ? dragFraction * duration : currentTime)))
                    Spacer()
                    Text(duration > 0 ? "-\(TwinFormat.sec2Time(max(0, Int(duration - currentTime))))" : "00:00")
                }
                .font(.system(size: TwinFont.Size.caption, weight: .medium, design: .monospaced))
                .foregroundStyle(TwinTheme.playerSecondaryText)
            }

            // 播放控制
            HStack(spacing: TwinSpacing.xl) {
                Button {
                    onPrev?()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .onMediaHoverDisc(diameter: 40)
                }
                .buttonStyle(.twinIcon)
                .disabled(onPrev == nil)
                .opacity(onPrev == nil ? 0.35 : 1)

                Button(action: onTogglePlay) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 56, height: 56)
                        .background {
                            Circle().fill(
                                LinearGradient(
                                    colors: [Color.white, Color(white: 0.90)],
                                    startPoint: .top, endPoint: .bottom))
                        }
                        .overlay(
                            Circle().strokeBorder(
                                LinearGradient(
                                    colors: [Color.white, Color.black.opacity(0.14)],
                                    startPoint: .top, endPoint: .bottom),
                                lineWidth: 0.6))
                        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                }
                .buttonStyle(.twinPress)

                Button {
                    onNext?()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .onMediaHoverDisc(diameter: 40)
                }
                .buttonStyle(.twinIcon)
                .disabled(onNext == nil)
                .opacity(onNext == nil ? 0.35 : 1)
            }
            .frame(maxWidth: .infinity)

            // 音量条
            HStack(spacing: TwinSpacing.s) {
                Button(action: onToggleMute) {
                    Image(systemName: isMuted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: TwinFont.Size.small))
                        .frame(width: 24, height: 24)
                        .onMediaHoverDisc(diameter: 26)
                }
                .buttonStyle(.twinIcon)
                Slider(value: Binding(get: { isMuted ? 0 : volume }, set: { onSetVolume($0) }), in: 0...1)
                    .tint(.white.opacity(0.85))
            }

            Spacer(minLength: 0)
        }
    }

    private var rightLyricsColumn: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            lyricsToolbar
            if loadingLyrics {
                VStack(spacing: TwinSpacing.s) {
                    ProgressView().tint(.white)
                    Text("正在匹配同步歌词…").font(TwinFont.small).foregroundStyle(TwinTheme.playerSecondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if document.isEmpty {
                VStack(spacing: TwinSpacing.m) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 36))
                        .foregroundStyle(.white.opacity(0.35))
                    Text("未自动匹配到歌词或字幕")
                        .font(TwinFont.sectionTitle)
                    Text("可点击右上角“搜索歌词”手动检索，或导入本地 .lrc 歌词文件")
                        .font(TwinFont.small)
                        .foregroundStyle(TwinTheme.playerSecondaryText)
                    HStack(spacing: TwinSpacing.s) {
                        Button("搜索在线歌词") {
                            let cleaned = LyricsService.cleanTrackQuery(rawTitle: title, rawAuthor: artist)
                            searchQuery = cleaned.track
                            showSearch = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        Button("导入 .lrc 文件") { importLRCFile() }
                            .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: TwinSpacing.l) {
                            Spacer().frame(height: 60)
                            ForEach(document.lines) { line in
                                lyricRow(line, isActive: activeIndex == line.id)
                                    .id(line.id)
                            }
                            Spacer().frame(height: 120)
                        }
                        .padding(.horizontal, TwinSpacing.s)
                    }
                    .onChange(of: activeIndex) { _, idx in
                        guard let idx else { return }
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(TwinSpacing.l)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
    }

    private var lyricsToolbar: some View {
        HStack(spacing: TwinSpacing.s) {
            Text(document.source.label)
                .font(TwinFont.meta)
                .foregroundStyle(TwinTheme.playerSecondaryText)
                .padding(.horizontal, TwinSpacing.s)
                .frame(height: 24)
                .twinCapsule(.onMedia)

            if document.hasTranslations {
                HStack(spacing: TwinSpacing.xs) {
                    ForEach(LyricDisplayMode.allCases) { mode in
                        Button(mode.title) { displayMode = mode }
                            .buttonStyle(.plain)
                            .font(.system(size: TwinFont.Size.caption, weight: displayMode == mode ? .semibold : .regular))
                            .foregroundStyle(.white)
                            .padding(.horizontal, TwinSpacing.s)
                            .frame(height: 24)
                            .twinCapsule(displayMode == mode ? .onMediaAccent(accent) : .onMedia)
                    }
                }
            }

            Spacer()

            if document.isSynced, !document.isEmpty {
                HStack(spacing: TwinSpacing.xs) {
                    Button("-0.5s") { timeOffset -= 0.5 }
                        .buttonStyle(.plain)
                        .font(.system(size: TwinFont.Size.caption, design: .monospaced))
                        .padding(.horizontal, 6).frame(height: 24)
                        .twinCapsule(.onMedia)
                    if abs(timeOffset) > 0.01 {
                        Text(String(format: "%+.1fs", timeOffset))
                            .font(.system(size: TwinFont.Size.caption, design: .monospaced))
                            .foregroundStyle(TwinTheme.playerSecondaryText)
                            .onTapGesture { timeOffset = 0 }
                    }
                    Button("+0.5s") { timeOffset += 0.5 }
                        .buttonStyle(.plain)
                        .font(.system(size: TwinFont.Size.caption, design: .monospaced))
                        .padding(.horizontal, 6).frame(height: 24)
                        .twinCapsule(.onMedia)
                }
                .help("微调歌词同步时间偏移")
            }

            Button {
                let cleaned = LyricsService.cleanTrackQuery(rawTitle: title, rawAuthor: artist)
                if searchQuery.isEmpty { searchQuery = cleaned.track }
                showSearch.toggle()
            } label: {
                Label("搜词", systemImage: "magnifyingglass")
                    .font(TwinFont.meta)
                    .padding(.horizontal, TwinSpacing.s)
                    .frame(height: 24)
                    .twinCapsule(.onMedia)
            }
            .buttonStyle(.twinPress)
            .popover(isPresented: $showSearch, arrowEdge: .bottom) {
                lyricsSearchPopover
            }

            Button {
                importLRCFile()
            } label: {
                Label("导入", systemImage: "doc.badge.plus")
                    .font(TwinFont.meta)
                    .padding(.horizontal, TwinSpacing.s)
                    .frame(height: 24)
                    .twinCapsule(.onMedia)
            }
            .buttonStyle(.twinPress)
            .help("导入本地 .lrc 歌词文件")
        }
    }

    private func lyricRow(_ line: LyricLine, isActive: Bool) -> some View {
        let primaryText: String? = switch displayMode {
        case .bilingual, .original: line.text
        case .translation: line.translation ?? line.text
        }
        let secondaryText: String? = displayMode == .bilingual ? line.translation : nil

        return Button {
            if document.isSynced { onSeek(max(0, line.time - timeOffset)) }
        } label: {
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                if let primaryText {
                    Text(primaryText)
                        .font(.system(size: isActive ? 24 : 18, weight: isActive ? .bold : .medium))
                        .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.45))
                }
                if let secondaryText, !secondaryText.isEmpty {
                    Text(secondaryText)
                        .font(.system(size: isActive ? 16 : 14, weight: isActive ? .medium : .regular))
                        .foregroundStyle(isActive ? Color.white.opacity(0.86) : Color.white.opacity(0.32))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.2), value: isActive)
    }

    private var lyricsSearchPopover: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.s) {
            HStack(spacing: TwinSpacing.s) {
                TextField("输入歌名 / 歌手", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { performSearch() }
                Button("搜索") { performSearch() }
                    .disabled(searching || searchQuery.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if searching {
                ProgressView().frame(maxWidth: .infinity).padding(TwinSpacing.m)
            } else if searchHits.isEmpty {
                Text("输入关键词搜索 LRCLIB 同步歌词").font(TwinFont.small).foregroundStyle(.secondary)
                    .padding(.vertical, TwinSpacing.s)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                        ForEach(searchHits.prefix(12)) { hit in
                            Button {
                                showSearch = false
                                loadingLyrics = true
                                Task {
                                    document = await LyricsService.resolveLyrics(for: hit)
                                    timeOffset = 0
                                    loadingLyrics = false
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
                                        .twinCapsule(.tinted(accent))
                                }
                                .padding(.vertical, TwinSpacing.xs)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(TwinSpacing.m)
        .frame(width: 340)
    }

    private func performSearch() {
        let q = searchQuery
        searching = true
        Task {
            let hits = await LyricsService.searchOnline(query: q)
            searchHits = hits
            searching = false
        }
    }

    private func loadBestLyrics() async {
        // 1. 优先使用外部已拉取的 YouTube 双语字幕
        if let ext = externalBilingualDoc, !ext.isEmpty {
            document = ext
            return
        }
        // 2. 其次使用 B 站视频自带 CC / 双语字幕
        if let fromSubs = LyricsDocument.fromSubtitleTracks(subtitleTracks, title: title, artist: artist), !fromSubs.isEmpty {
            document = fromSubs
            return
        }
        // 3. 回退在线匹配 LRCLIB 同步歌词
        guard !title.isEmpty else { return }
        loadingLyrics = true
        if let online = await LyricsService.fetchOnline(title: title, artist: artist, duration: duration > 0 ? duration : nil) {
            document = online
        }
        loadingLyrics = false
    }

    private func importLRCFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return }
        document = LyricsDocument.parseLRC(text, title: title, artist: artist, source: .imported)
        timeOffset = 0
    }
}
