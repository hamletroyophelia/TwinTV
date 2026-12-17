import SwiftUI

/// 播放器内的统一设置面板（玻璃浮层）：所有与“正在看的这个视频”有关、且不在控制条上的选项都在这里，
/// 不用离开播放器去设置窗口。分三栏：弹幕、字幕、画面。
/// 选项与设置窗口共用同一组 UserDefaults 键，改哪里都立即生效。
struct PlayerSettingsPanel: View {
    let model: PlaybackControlsModel
    var onOpenAppSettings: (() -> Void)?
    /// 点播时传入：画质选项立即作用于正在看的视频。
    var stream: PlayerModel?

    enum Tab: String, CaseIterable, Hashable {
        case danmaku = "弹幕", subtitle = "字幕", video = "画面"
        var title: String { rawValue }
    }

    @State private var tab: Tab = .danmaku
    /// 当前页内容的实际高度：面板按它定高，超过 440pt 才滚动。
    @State private var contentHeight: CGFloat = 300

    // 弹幕
    @AppStorage(DanmakuSettings.Key.area) private var area = 100.0
    @AppStorage(DanmakuSettings.Key.alpha) private var alpha = 80.0
    @AppStorage(DanmakuSettings.Key.fontSize) private var fontSize = 30.0
    @AppStorage(DanmakuSettings.Key.speed) private var speed = 100.0
    @AppStorage(DanmakuSettings.Key.showTop) private var showTop = true
    @AppStorage(DanmakuSettings.Key.showBottom) private var showBottom = true
    @AppStorage(DanmakuSettings.Key.showScroll) private var showScroll = true
    @AppStorage(DanmakuSettings.Key.showColor) private var showColor = true
    @AppStorage(DanmakuSettings.Key.showSpecial) private var showSpecial = true
    @AppStorage(DanmakuSettings.Key.smoothFade) private var smoothFade = true
    @AppStorage(DanmakuSettings.Key.protectSubtitles) private var protectSubtitles = true
    @AppStorage(DanmakuSettings.Key.smartMask) private var smartMask = false
    @AppStorage(DanmakuSettings.Key.maxOnScreen) private var maxOnScreen = 0
    @AppStorage(FontSettings.danmakuFontKey) private var danmakuFont = ""
    @AppStorage(FontSettings.danmakuStrokeWidthKey) private var danmakuStroke = 3.5
    @AppStorage(FontSettings.danmakuShadowKey) private var danmakuShadow = true
    @AppStorage(DanmakuSettings.Key.filterLevel) private var level = 1
    @AppStorage(DanmakuSettings.Key.blockWords) private var blockWords = ""
    @AppStorage(DanmakuSettings.Key.mergeRepeats) private var mergeRepeats = false
    @State private var newBlockWord = ""
    @State private var sleepTimer = SleepTimer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            TwinTabBar(tabs: Tab.allCases, selection: $tab, title: \.title, compact: true, frosted: true)
                .frame(maxWidth: .infinity)
            // 放得下就按内容高度显示；太长（超过 440pt）时改成可滚动，面板不会超出播放器。
            ScrollView {
                paneContent
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 40), 440))
            Divider()
            HStack(spacing: TwinSpacing.s) {
                Button {
                    model.toggleABLoopMark()
                } label: {
                    HStack(spacing: TwinSpacing.xs) {
                        Image(systemName: "repeat")
                            .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                        Text(model.abLoop.shortLabel)
                            .font(TwinFont.meta)
                            .monospacedDigit()
                    }
                    .foregroundStyle(model.abLoop.hasMark ? TwinTheme.bilibiliText : TwinTheme.fontGrey)
                    .padding(.horizontal, TwinSpacing.s)
                    .frame(height: 24)
                    .twinCapsule(model.abLoop.hasMark ? .tinted(TwinTheme.bilibili) : .neutral)
                }
                .buttonStyle(.twinPress)
                .help("A-B 片段循环（⌘⇧L）")
                Menu {
                    ForEach(SleepTimer.Preset.allCases) { preset in
                        Button(preset.title) { sleepTimer.start(minutes: preset.rawValue) }
                    }
                } label: {
                    HStack(spacing: TwinSpacing.xs) {
                        Image(systemName: sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz")
                            .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                        Text(sleepTimer.remainingText.map { "定时 \($0)" } ?? "定时")
                            .font(TwinFont.meta)
                            .monospacedDigit()
                    }
                    .foregroundStyle(sleepTimer.isActive ? TwinTheme.bilibiliText : TwinTheme.fontGrey)
                    .padding(.horizontal, TwinSpacing.s)
                    .frame(height: 24)
                    .twinCapsule(sleepTimer.isActive ? .tinted(TwinTheme.bilibili) : .neutral)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer()
                if let onOpenAppSettings {
                    Button("全部设置…", action: onOpenAppSettings)
                        .buttonStyle(.link)
                        .font(TwinFont.meta)
                }
            }
        }
        .padding(TwinSpacing.l)
        .frame(width: 320)
    }

    private var danmakuPane: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            labeledSlider("不透明度", value: $alpha, range: 10...100, step: 5, suffix: "%")
            labeledSlider("字号", value: $fontSize, range: 18...48, step: 1, suffix: "")
            Picker("显示区域", selection: $area) {
                Text("1/4").tag(25.0)
                Text("半屏").tag(50.0)
                Text("3/4").tag(75.0)
                Text("全屏").tag(100.0)
            }
            .pickerStyle(.segmented)
            // 上游：速度值越大，弹幕在屏幕上停留越久（越慢）。
            Picker("速度", selection: $speed) {
                Text("慢").tag(125.0)
                Text("适中").tag(100.0)
                Text("快").tag(75.0)
            }
            .pickerStyle(.segmented)
            HStack {
                Toggle("滚动", isOn: $showScroll)
                Toggle("顶部", isOn: $showTop)
                Toggle("底部", isOn: $showBottom)
                Toggle("彩色", isOn: $showColor)
            }
            .toggleStyle(.checkbox)
            HStack(spacing: TwinSpacing.m) {
                Toggle("高级特效", isOn: $showSpecial)
                Toggle("平滑渐隐", isOn: $smoothFade)
                Toggle("防挡字幕", isOn: $protectSubtitles)
                Toggle("投影", isOn: $danmakuShadow)
            }
            .toggleStyle(.checkbox)
            Toggle("智能防挡人像（Neural Engine 实时识别主体）", isOn: $smartMask)
                .toggleStyle(.switch)
                .controlSize(.small)
            Picker("同屏上限", selection: $maxOnScreen) {
                Text("不限").tag(0)
                Text("35 条").tag(35)
                Text("60 条").tag(60)
                Text("100 条").tag(100)
            }
            .pickerStyle(.segmented)
            labeledSlider("描边粗细", value: $danmakuStroke, range: 1...6, step: 0.5, suffix: "px")
            Picker("弹幕字体", selection: $danmakuFont) {
                Text("系统默认").tag("")
                ForEach(FontSettings.availableFontFamilies().prefix(18), id: \.self) { family in
                    Text(family).tag(family)
                }
            }
            Stepper("屏蔽等级：\(level) 级以下", value: $level, in: 1...10)
            Toggle("合并重复弹幕", isOn: $mergeRepeats)
            HStack(spacing: 6) {
                TextField("添加屏蔽词（/正则/）", text: $newBlockWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addBlockWord)
                Button("屏蔽", action: addBlockWord).disabled(newBlockWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !blockWords.isEmpty {
                Text("已屏蔽 \(FeedFilter.lines(blockWords).count) 条（在设置 › 弹幕里编辑）")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func addBlockWord() {
        let word = newBlockWord.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { return }
        blockWords = (FeedFilter.lines(blockWords) + [word]).joined(separator: "\n")
        newBlockWord = ""
    }

    private var paneContent: some View {
        Group {
            switch tab {
            case .danmaku: danmakuPane
            case .subtitle:
                SubtitleSettingsPane(
                    accent: TwinTheme.bilibili,
                    tracks: model.subtitleTracks,
                    selectedTrackID: model.subtitlesEnabled ? model.selectedSubtitleTrackID : nil,
                    onSelectTrack: { model.selectSubtitle($0) },
                    onStyleChanged: { model.applySubtitleStyle() })
            case .video: videoPane
            }
        }
        .font(TwinFont.body)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var videoPane: some View {
        VideoSettingsPane(stream: stream)
    }

    private func labeledSlider(
        _ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, suffix: String
    ) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range, step: step)
            Text("\(Int(value.wrappedValue))\(suffix)").font(TwinFont.stat).frame(width: 40, alignment: .trailing)
        }
    }
}

/// 播放器内字幕样式设置面板（B 站与 YouTube 播放器共用，直接同步 `FontSettings` 持久化键）。
struct SubtitleSettingsPane: View {
    var accent: Color = TwinTheme.bilibili
    var tracks: [PlaybackMediaTrack] = []
    var selectedTrackID: String? = nil
    var onSelectTrack: ((PlaybackMediaTrack?) -> Void)? = nil
    var onStyleChanged: (() -> Void)? = nil

    @AppStorage(FontSettings.subtitleFontKey) private var subtitleFont = ""
    @AppStorage(FontSettings.subtitleFontSizeKey) private var subtitleSize = 18.0
    @AppStorage(FontSettings.subtitleBgOpacityKey) private var subtitleBgOpacity = 0.68
    @AppStorage(FontSettings.subtitleTextColorKey) private var subtitleColorRaw = FontSettings.SubtitleColorPreset.white.rawValue
    @AppStorage(FontSettings.subtitleBottomOffsetKey) private var subtitleBottomOffset = 0.0
    @AppStorage(DanmakuSettings.Key.protectSubtitles) private var protectSubtitles = true

    private var colorPreset: FontSettings.SubtitleColorPreset {
        FontSettings.SubtitleColorPreset(rawValue: subtitleColorRaw) ?? .white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            if !tracks.isEmpty, let onSelectTrack {
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    Text("字幕轨道").font(TwinFont.small).foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        TwinChip(title: "关闭", selected: selectedTrackID == nil, accent: accent) {
                            onSelectTrack(nil)
                        }
                        ForEach(tracks) { track in
                            TwinChip(title: track.title, selected: selectedTrackID == track.id, accent: accent) {
                                onSelectTrack(track)
                            }
                        }
                    }
                }
                Divider()
            }

            HStack {
                Text("字号")
                Slider(value: $subtitleSize, in: 13...32, step: 1).tint(accent)
                Text("\(Int(subtitleSize))pt").font(TwinFont.stat).frame(width: 40, alignment: .trailing)
            }

            HStack {
                Text("背景")
                Slider(value: $subtitleBgOpacity, in: 0...0.95, step: 0.05).tint(accent)
                Text("\(Int((subtitleBgOpacity * 100).rounded()))%").font(TwinFont.stat).frame(width: 40, alignment: .trailing)
            }

            HStack {
                Text("位置")
                Slider(value: $subtitleBottomOffset, in: 0...80, step: 4).tint(accent)
                Text("+\(Int(subtitleBottomOffset))").font(TwinFont.stat).frame(width: 40, alignment: .trailing)
            }

            HStack(spacing: TwinSpacing.s) {
                Text("颜色")
                Spacer()
                ForEach(FontSettings.SubtitleColorPreset.allCases) { preset in
                    Button {
                        subtitleColorRaw = preset.rawValue
                    } label: {
                        HStack(spacing: TwinSpacing.xs) {
                            Circle()
                                .fill(preset.swiftUIColor)
                                .frame(width: 12, height: 12)
                                .overlay(Circle().stroke(Color.black.opacity(0.25), lineWidth: 0.5))
                            Text(preset.title).font(TwinFont.caption)
                        }
                        .padding(.horizontal, TwinSpacing.s)
                        .frame(height: 24)
                        .twinCapsule(preset == colorPreset ? .tinted(accent) : .neutral)
                    }
                    .buttonStyle(.twinPress)
                }
            }

            Picker("字体", selection: $subtitleFont) {
                Text("跟随系统").tag("")
                ForEach(FontSettings.availableFontFamilies(), id: \.self) { family in
                    Text(family).tag(family)
                }
            }

            Toggle("弹幕防挡字幕", isOn: $protectSubtitles)

            // 实时样式预览
            VStack(spacing: 2) {
                Text("这是一行字幕样式预览")
                    .font(FontSettings.swiftUIFont(family: subtitleFont, size: min(22, subtitleSize), weight: .semibold))
                    .foregroundStyle(colorPreset.swiftUIColor)
                Text("Subtitle live preview")
                    .font(FontSettings.swiftUIFont(family: subtitleFont, size: max(11, min(18, subtitleSize * 0.82)), weight: .medium))
                    .foregroundStyle(colorPreset.swiftUIColor.opacity(0.9))
            }
            .padding(.horizontal, TwinSpacing.m)
            .padding(.vertical, TwinSpacing.s)
            .frame(maxWidth: .infinity)
            .background(
                Color.black.opacity(max(0.2, subtitleBgOpacity)),
                in: RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
        }
        .onChange(of: "\(subtitleFont)|\(subtitleSize)|\(subtitleBgOpacity)|\(subtitleColorRaw)|\(subtitleBottomOffset)") {
            onStyleChanged?()
        }
    }
}
