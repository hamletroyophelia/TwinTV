import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 哔哩哔哩音乐模式：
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
    @State private var manualChoice = false
    @State private var searchTask: Task<Void, Never>?
    @State private var selectionTask: Task<Void, Never>?
    @State private var searched = false
    @State private var displayMode: LyricDisplayMode = .bilingual
    @State private var timeOffset: Double = 0
    @State private var showSearch = false
    @State private var searchQuery = ""
    @State private var searchHits: [LRCSearchHit] = []
    @State private var searching = false
    @State private var isDragging = false
    @State private var dragFraction = 0.0
    @State private var hoveredLineIndex: Int?
    @State private var isHoveringLyrics = false
    @State private var isHoveringCover = false
    @State private var autoScrollPausedUntil: Date = .distantPast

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
        .environment(\.colorScheme, .dark)
        .task(id: "\(title)|\(artist)|\(subtitleTracks.count)|\(manualChoice)") {
            guard !manualChoice else { return }
            await loadBestLyrics()
        }
        .onChange(of: searchQuery) {
            searchTask?.cancel()
            searchHits = []
            searching = false
            searched = false
        }
        .onDisappear {
            searchTask?.cancel()
            selectionTask?.cancel()
        }
    }

    private var ambientBackground: some View {
        ZStack {
            FluidAmbientBackground(
                coverURL: coverURL,
                accent: accent,
                isPlaying: isPlaying
            )
            // 柔和暗角与垂直对比遮罩，保证专辑封面与同步歌词在任意亮色封面上都清晰锐利
            RadialGradient(
                colors: [Color.black.opacity(0.16), Color.black.opacity(0.54)],
                center: .center,
                startRadius: 120,
                endRadius: 900
            )
            LinearGradient(
                colors: [
                    Color.black.opacity(0.32),
                    Color.black.opacity(0.14),
                    Color.black.opacity(0.48),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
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

            // 专辑封面卡片（随播放状态轻微呼吸缩放 + 镜面玻璃高光描边与柔和投影）
            let coverShape = RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous)
            let coverScale: CGFloat = TwinMotion.reduced ? 1.0 : (isPlaying ? (isHoveringCover ? 1.02 : 1.0) : 0.92)
            ZStack {
                coverShape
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
            .clipShape(coverShape)
            .twinSpecularGlass(in: coverShape, accent: accent, hovered: isHoveringCover, onMedia: true)
            .scaleEffect(coverScale)
            .shadow(
                color: .black.opacity(isPlaying ? 0.44 : 0.24),
                radius: isPlaying ? 26 : 12,
                y: isPlaying ? 14 : 6
            )
            .shadow(
                color: accent.opacity(isPlaying ? 0.20 : 0.04),
                radius: isPlaying ? 32 : 10,
                y: 0
            )
            .onHover { isHoveringCover = $0 }
            .animation(TwinMotion.reduced ? TwinMotion.fade : TwinMotion.lyricSpring, value: isPlaying)
            .animation(TwinMotion.hover, value: isHoveringCover)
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
        let panelShape = RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous)
        let currentActiveIndex = activeIndex
        return VStack(alignment: .leading, spacing: TwinSpacing.m) {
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
                        LazyVStack(alignment: .leading, spacing: TwinSpacing.mPlus) {
                            Spacer().frame(height: 110)
                            ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                                lyricRow(line, index: index, activeIndex: currentActiveIndex, proxy: proxy)
                                    .id(index)
                            }
                            Spacer().frame(height: 160)
                        }
                        .padding(.horizontal, TwinSpacing.s)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.10),
                                .init(color: .black, location: 0.88),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onHover { hovering in
                        isHoveringLyrics = hovering
                        if !hovering {
                            hoveredLineIndex = nil
                            if let idx = activeIndex, Date() >= autoScrollPausedUntil {
                                withAnimation(TwinMotion.reduced ? TwinMotion.fade : TwinMotion.lyricSpring) {
                                    proxy.scrollTo(idx, anchor: .center)
                                }
                            }
                        }
                    }
                    .onScrollPhaseChange { _, newPhase in
                        switch newPhase {
                        case .interacting, .decelerating:
                            autoScrollPausedUntil = Date().addingTimeInterval(3.5)
                        default:
                            break
                        }
                    }
                    .onChange(of: currentActiveIndex) { _, idx in
                        guard let idx, !isHoveringLyrics, Date() >= autoScrollPausedUntil else { return }
                        withAnimation(TwinMotion.reduced ? TwinMotion.fade : TwinMotion.lyricSpring) {
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(TwinSpacing.l)
        .twinSpecularGlass(in: panelShape, accent: accent, onMedia: true)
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

    /// 计算单行歌词的播放进度（0...1），用于当前行平滑卡拉 OK 高亮推进。
    private func lineProgress(for line: LyricLine, at index: Int) -> Double {
        guard document.isSynced else { return 1.0 }
        let start = line.time
        let end: Double = {
            if let explicitEnd = line.endTime, explicitEnd > start + 0.15 {
                return explicitEnd
            }
            if index + 1 < document.lines.count {
                let nextTime = document.lines[index + 1].time
                if nextTime > start + 0.15 { return nextTime }
            }
            if duration > start + 0.15 { return duration }
            return start + 4.0
        }()
        let elapsed = (currentTime + timeOffset) - start
        return min(1.0, max(0.0, elapsed / max(0.25, end - start)))
    }

    private func lyricRow(_ line: LyricLine, index: Int, activeIndex: Int?, proxy: ScrollViewProxy) -> some View {
        let isActive = activeIndex == index
        let isHovered = hoveredLineIndex == index

        // 与当前行的距离：非同步纯文本歌词不做景深模糊；同步歌词按距离阶梯计算模糊、透明与缩放
        let distance: Int? = {
            guard document.isSynced else { return nil }
            if let activeIdx = activeIndex {
                return abs(index - activeIdx)
            }
            return index + 1
        }()

        let baseBlur: CGFloat
        let baseOpacity: Double
        let baseScale: CGFloat
        if let d = distance {
            switch d {
            case 0:
                baseBlur = 0
                baseOpacity = 1.0
                baseScale = 1.04
            case 1:
                baseBlur = 1.0
                baseOpacity = 0.62
                baseScale = 0.98
            case 2:
                baseBlur = 2.2
                baseOpacity = 0.42
                baseScale = 0.96
            default:
                baseBlur = 3.4
                baseOpacity = 0.28
                baseScale = 0.95
            }
        } else {
            baseBlur = 0
            baseOpacity = 0.86
            baseScale = 1.0
        }

        // 悬停去模糊：悬停任意非当前行时立即清除景深模糊并提亮，点击直接跳转
        let effectiveBlur: CGFloat = isHovered ? 0 : baseBlur
        let effectiveOpacity: Double = isHovered ? (isActive ? 1.0 : 0.92) : baseOpacity
        let effectiveScale: CGFloat = TwinMotion.reduced ? 1.0 : (isHovered && !isActive ? 1.0 : baseScale)

        let primaryText: String? = switch displayMode {
        case .bilingual, .original: line.text
        case .translation: line.translation ?? line.text
        }
        let secondaryText: String? = displayMode == .bilingual ? line.translation : nil
        let progress = isActive ? lineProgress(for: line, at: index) : 0.0

        return Button {
            guard document.isSynced else { return }
            autoScrollPausedUntil = .distantPast
            onSeek(max(0, line.time - timeOffset))
            withAnimation(TwinMotion.reduced ? TwinMotion.fade : TwinMotion.lyricSpring) {
                proxy.scrollTo(index, anchor: .center)
            }
        } label: {
            HStack(alignment: .center, spacing: TwinSpacing.m) {
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    if let primaryText {
                        if isActive && document.isSynced {
                            // 当前行：饱满亮白 + 卡拉 OK 柔和进度扫光与微弱辉光
                            Text(primaryText)
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.76))
                                .overlay(alignment: .leading) {
                                    Text(primaryText)
                                        .font(.system(size: 26, weight: .bold))
                                        .foregroundStyle(Color.white)
                                        .shadow(color: Color.white.opacity(0.32), radius: 10, y: 0)
                                        .mask {
                                            GeometryReader { geo in
                                                let fillWidth = max(0, geo.size.width * progress)
                                                let feather: CGFloat = 28
                                                HStack(spacing: 0) {
                                                    Rectangle()
                                                        .fill(Color.white)
                                                        .frame(width: fillWidth)
                                                    LinearGradient(
                                                        colors: [Color.white, Color.clear],
                                                        startPoint: .leading,
                                                        endPoint: .trailing
                                                    )
                                                    .frame(width: feather)
                                                    Spacer(minLength: 0)
                                                }
                                            }
                                        }
                                }
                                .shadow(color: accent.opacity(0.24), radius: 14, y: 0)
                        } else {
                            Text(primaryText)
                                .font(.system(size: isActive ? 26 : 19, weight: isActive ? .bold : .semibold))
                                .foregroundStyle(Color.white)
                        }
                    }
                    if let secondaryText, !secondaryText.isEmpty {
                        Text(secondaryText)
                            .font(.system(size: isActive ? 16 : 14, weight: isActive ? .medium : .regular))
                            .foregroundStyle(Color.white.opacity(isActive ? 0.88 : 0.72))
                    }
                }
                .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                if isHovered && document.isSynced && !isActive {
                    Text(TwinFormat.sec2Time(Int(max(0, line.time))))
                        .font(.system(size: TwinFont.Size.caption, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.78))
                        .padding(.horizontal, TwinSpacing.s)
                        .frame(height: 22)
                        .twinCapsule(.onMedia)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, TwinSpacing.m)
            .padding(.vertical, TwinSpacing.sPlus)
            .frame(maxWidth: .infinity, alignment: .leading)
            .twinHoverPill(accent: accent, active: isHovered, onMedia: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(effectiveOpacity)
        .blur(radius: effectiveBlur)
        .scaleEffect(effectiveScale, anchor: .leading)
        .onHover { hovering in
            if hovering {
                hoveredLineIndex = index
            } else if hoveredLineIndex == index {
                hoveredLineIndex = nil
            }
        }
        .animation(TwinMotion.reduced ? TwinMotion.fade : TwinMotion.lyricSpring, value: activeIndex)
        .animation(TwinMotion.hover, value: isHovered)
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
                Text(searched ? "暂无结果，请检查网络或更换关键词。" : "输入关键词搜索同步歌词").font(TwinFont.small).foregroundStyle(.secondary)
                    .padding(.vertical, TwinSpacing.s)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                        ForEach(searchHits.prefix(12)) { hit in
                            Button {
                                showSearch = false
                                manualChoice = true
                                selectionTask?.cancel()
                                loadingLyrics = true
                                selectionTask = Task {
                                    let result = await LyricsService.resolveLyrics(for: hit)
                                    guard !Task.isCancelled else { return }
                                    document = result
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
        searchTask?.cancel()
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searching = true
        searchTask = Task {
            let hits = await LyricsService.searchOnline(query: q)
            guard !Task.isCancelled else { return }
            searchHits = hits
            searching = false
            searched = true
        }
    }

    private func loadBestLyrics() async {
        loadingLyrics = false
        document = LyricsDocument()
        timeOffset = 0
        if let fromSubs = LyricsDocument.fromSubtitleTracks(subtitleTracks, title: title, artist: artist), !fromSubs.isEmpty {
            document = fromSubs
            return
        }
        guard !title.isEmpty else { return }
        loadingLyrics = true
        let online = await LyricsService.fetchOnline(title: title, artist: artist, duration: duration > 0 ? duration : nil)
        guard !Task.isCancelled, !manualChoice else { return }
        if let online { document = online }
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
        selectionTask?.cancel()
        loadingLyrics = false
        manualChoice = true
        document = LyricsDocument.parseLRC(text, title: title, artist: artist, source: .imported)
        timeOffset = 0
    }
}
