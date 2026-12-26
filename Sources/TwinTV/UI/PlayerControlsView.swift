import SwiftUI

/// 播放器底部双层控制面板：上层是时间轴，下层是音量与播放功能。
///
/// 控件只操作外部传入的播放器状态模型；全屏、画中画、设置和选集由播放页提供回调。
struct PlayerControlsView: View {
    let model: PlaybackControlsModel
    @Binding var danmakuOn: Bool
    let onToggleFullScreen: () -> Void
    let onOpenSettings: (() -> Void)?
    let onShowPlaylist: (() -> Void)?
    /// 点播的清晰度 / 音质（直播为 nil，不显示菜单）。
    var stream: PlayerModel?
    /// 拖动控制条：位移（相对按下时）与结束；双击把手复位。
    var onDrag: ((CGSize) -> Void)?
    var onDragEnded: (() -> Void)?
    var onResetPosition: (() -> Void)?
    /// 直播：不显示进度条与快进快退，改为“直播中”标记与“回到最新”按钮。
    var onGoLive: (() -> Void)?
    /// 直播的画质菜单（与点播的清晰度菜单同一位置、同一样式）。
    var liveQualityMenu: AnyView?
    /// 内嵌播放器里随播放器宽度缩小（不放大）；全屏不缩放。
    var chromeScale: ChromeScale? = nil
    @State private var seekPreview: SeekPreviewState?
    @State private var thumbVersion = 0
    @State private var lastThumb: CGImage?
    @State private var hoveringDock = false
    @AppStorage(PlayerPreferences.seekStepKey) private var rawSeekStep = 10.0
    private var seekStep: Double { PlayerPreferences.validSeekStep(rawSeekStep) }

    var body: some View { content.chromeScaled(chromeScale) }

    @ViewBuilder private var content: some View {
        VStack(spacing: TwinSpacing.s) {
            if onDrag != nil {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.62), Color.white.opacity(0.28)],
                            startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5))
                    .frame(width: 36, height: 4)
                    .padding(.top, -4)
                    .padding(.bottom, -2)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { onResetPosition?() }
                    .help("拖动控制条；双击复位")
            }
            if onGoLive == nil {
                // 单独成视图：播放中每秒 4 次的进度更新只重画这一行，不重算整个控制条（三套按钮排布 + 玻璃）。
                PlaybackTimeRow(
                    model: model,
                    extras: stream?.seekExtras ?? SeekBarExtras(),
                    onPreviewChange: { seekPreview = $0 })
            }

            // 画面较窄时依次省略音量条、快进快退，保证右端的全屏按钮始终在可点击范围内。
            ViewThatFits(in: .horizontal) {
                buttonRow(showVolume: true, showSkip: true)
                buttonRow(showVolume: false, showSkip: true)
                buttonRow(showVolume: false, showSkip: false)
            }
            .foregroundStyle(TwinTheme.playerForeground)
        }
        .padding(.horizontal, TwinSpacing.l)
        .padding(.vertical, 11)
        .contentShape(RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous))
        // 控件自己的手势（按钮、进度条、音量条）优先；空白处拖动移动整个控制条。
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { onDrag?($0.translation) }
                .onEnded { _ in onDragEnded?() },
            including: onDrag == nil ? .subviews : .all)
        .playerGlass(
            in: RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous),
            interactive: true,
            tint: TwinTheme.playerGlassTint,
            hovered: hoveringDock)
        .twinShadow(.overlay)
        .onHover { hoveringDock = $0 }
        .animation(TwinMotion.osdReveal, value: hoveringDock)
        .overlay(alignment: .topTrailing) {
            if let notice = model.notice {
                Text(notice)
                    .font(.system(size: TwinFont.Size.caption, weight: .medium))
                    .foregroundStyle(TwinTheme.playerForeground)
                    .padding(.horizontal, TwinSpacing.sPlus)
                    .padding(.vertical, 5)
                    .playerGlass(in: Capsule(), tint: TwinTheme.playerGlassTint)
                    .offset(x: 4, y: -30)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let thumb = model.screenshotThumbnail {
                Button {
                    model.revealLastScreenshot()
                    model.dismissThumbnail()
                } label: {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: thumb.size.width, height: thumb.size.height)
                        .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous)
                                .strokeBorder(TwinTheme.playerPrimaryText, lineWidth: 2))
                        .twinShadow(.floating)
                }
                .buttonStyle(.twinPress)
                .help("在访达中显示截图")
                .offset(x: 4, y: -(thumb.size.height + 40))
                .transition(.scale(scale: 0.8, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .overlay(alignment: .top) {
            if let seekPreview, onGoLive == nil, model.duration > 0 {
                let extras = stream?.seekExtras ?? SeekBarExtras()
                let rawX = (seekPreview.fraction - 0.5) * seekPreview.barWidth
                let halfSpan = max(0, seekPreview.barWidth / 2 - 44)
                let clampedX = min(max(rawX, -halfSpan), halfSpan)
                SeekPreviewBubble(
                    fraction: seekPreview.fraction,
                    progress: model.duration > 0 ? model.currentTime / model.duration : 0,
                    duration: model.duration,
                    isDragging: seekPreview.isDragging,
                    extras: extras,
                    thumbVersion: $thumbVersion,
                    lastThumb: $lastThumb)
                .fixedSize()
                .alignmentGuide(.top) { $0[.bottom] + TwinSpacing.s }
                .offset(x: clampedX)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if model.holdSpeeding {
                Label("\(PlayerPreferences.holdRate.formatted(.number.precision(.fractionLength(0...2))))× 加速中", systemImage: "forward.fill")
                    .font(.system(size: TwinFont.Size.small, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, TwinSpacing.m)
                    .frame(height: 28)
                    .twinCapsule(.onMediaAccent(TwinTheme.bilibili))
                    .playerGlass(in: Capsule(), tint: TwinTheme.playerGlassTint)
                    .offset(y: -40)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(TwinMotion.feedbackIn, value: model.holdSpeeding)
        .animation(TwinMotion.feedbackIn, value: model.notice)
        .animation(TwinMotion.pop, value: model.screenshotThumbnail)
        .onChange(of: stream?.seekExtras.shots) { _, _ in lastThumb = nil }
    }

    private func buttonRow(showVolume: Bool, showSkip: Bool) -> some View {
        HStack(spacing: TwinSpacing.s) {
            if showVolume {
            Button(action: model.toggleMute) {
                Image(systemName: volumeIcon)
                    .font(.system(size: TwinFont.Size.title, weight: .medium))
                    .frame(width: 28, height: 30)
                    .onMediaHoverDisc()
            }
            .buttonStyle(.twinIcon)
            .help(model.isMuted ? "取消静音" : "静音")

            PlayerVolumeSlider(volume: model.volume, onSet: model.setVolume)
                .frame(width: 96)
                .help("音量")
            }

            Spacer(minLength: 6)

            if let onGoLive {
                HStack(spacing: 5) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text("直播中").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                }
                TwinIconButton.onMedia(systemImage: "arrow.clockwise", help: "刷新到最新直播画面", action: onGoLive)
            }
            if showSkip && onGoLive == nil {
                TwinIconButton.onMedia(systemImage: "gobackward.\(Int(seekStep))", help: "后退 \(Int(seekStep)) 秒") {
                    model.skip(-seekStep)
                }
            }
            TwinIconButton.onMedia(
                systemImage: model.isPlaying ? "pause.fill" : "play.fill",
                help: model.isPlaying ? "暂停（空格）" : "播放（空格）",
                emphasized: true
            ) {
                model.togglePlayback()
            }
            if showSkip && onGoLive == nil {
                TwinIconButton.onMedia(systemImage: "goforward.\(Int(seekStep))", help: "前进 \(Int(seekStep)) 秒") {
                    model.skip(seekStep)
                }
            }

            if model.hasSubtitles {
                subtitleControl
            }

            if model.audioTracks.count > 1 {
                audioTrackMenu
            }

            Button {
                danmakuOn.toggle()
            } label: {
                Text("D")
                    .font(.system(size: TwinFont.Size.large, weight: .bold, design: .rounded))
                    .foregroundStyle(danmakuOn ? Color.white : TwinTheme.playerSecondaryText)
                    .frame(width: 30, height: 30)
                    .onMediaHoverDisc(visible: !danmakuOn)
                    .onMediaAccentCircle(active: danmakuOn, accent: TwinTheme.bilibili)
                    .contentShape(Circle())
            }
            .buttonStyle(.twinIcon)
            .animation(TwinMotion.quick, value: danmakuOn)
            // 快捷键 D 由菜单栏“播放 › 显示弹幕”统一提供。
            .help(danmakuOn ? "关闭弹幕（D）" : "打开弹幕（D）")

            if let stream { sponsorPill(stream) }
            if let stream, !stream.qualityOptions.isEmpty {
                StreamMenuButton(stream: stream)
            }
            if let liveQualityMenu { liveQualityMenu }

            if onGoLive == nil {
                PlayStrategyButton(accent: TwinTheme.bilibili)
                SpeedMenuButton(model: model)
            }

            TwinIconButton.onMedia(
                systemImage: model.fullScreenActive
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                help: model.fullScreenActive ? "退出全屏" : "全屏",
                active: model.fullScreenActive
            ) {
                onToggleFullScreen()
            }
        }
    }

    /// 空降助手：刚自动跳过时显示“已跳过… · 撤销”，处在“显示按钮”的片段里时显示“跳过…”。
    @ViewBuilder
    private func sponsorPill(_ stream: PlayerModel) -> some View {
        if let notice = stream.skipNotice {
            Button(action: stream.undoSkip) {
                HStack(spacing: TwinSpacing.xs) {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: TwinFont.Size.tiny, weight: .bold))
                    Text("\(notice.title) · 撤销").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .twinCapsule(.onMedia)
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .transition(.opacity)
        } else if let seg = stream.manualSkip {
            Button(action: stream.skipCurrentSegment) {
                HStack(spacing: TwinSpacing.xs) {
                    Text("跳过\(seg.category.title)").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                    Image(systemName: "forward.end.fill").font(.system(size: TwinFont.Size.tiny, weight: .bold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .twinCapsule(.filled(Color(rgb: seg.category.color)))
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .help("空降助手：跳过这段\(seg.category.title)")
            .transition(.opacity)
        } else if let highlight = stream.sponsorHighlight {
            Button(action: stream.jumpToHighlight) {
                HStack(spacing: TwinSpacing.xs) {
                    Image(systemName: "paperplane.fill").font(.system(size: TwinFont.Size.tiny, weight: .bold))
                    Text("空降 \(TwinFormat.sec2Time(Int(highlight.time)))").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .twinCapsule(.onMediaAccent(TwinTheme.bilibili))
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .help("空降助手：跳转到社区标注的高能空降点")
            .transition(.opacity)
        }
    }

    private var volumeIcon: String {
        if model.isMuted || model.volume == 0 { return "speaker.slash.fill" }
        if model.volume < 0.34 { return "speaker.wave.1.fill" }
        if model.volume < 0.68 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    /// 单条字幕直接点按开关；多条字幕弹出菜单直选，不再需要在设置面板里重复放一份字幕选择器。
    @ViewBuilder
    private var subtitleControl: some View {
        if model.subtitleTracks.count > 1 {
            Menu {
                Button {
                    model.selectSubtitle(nil)
                } label: {
                    if !model.subtitlesEnabled { Label("关闭", systemImage: "checkmark") } else { Text("关闭") }
                }
                Section("字幕") {
                    ForEach(model.subtitleTracks) { track in
                        Button {
                            model.selectSubtitle(track)
                        } label: {
                            if model.subtitlesEnabled, model.selectedSubtitleTrackID == track.id {
                                Label(track.title, systemImage: "checkmark")
                            } else {
                                Text(track.title)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: model.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
                    .font(.system(size: TwinFont.Size.title, weight: .medium))
                    .foregroundStyle(model.subtitlesEnabled ? Color.white : TwinTheme.playerForeground)
                    .frame(width: 30, height: 30)
                    .onMediaHoverDisc(visible: !model.subtitlesEnabled)
                    .onMediaAccentCircle(active: model.subtitlesEnabled, accent: TwinTheme.bilibili)
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(subtitleHelp)
        } else {
            TwinIconButton.onMedia(
                systemImage: model.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble",
                help: subtitleHelp,
                active: model.subtitlesEnabled,
                action: model.toggleSubtitles
            )
        }
    }

    /// 只有存在多条音轨时才显示；点开直选音轨（画质/杜比音质已在清晰度菜单里）。
    private var audioTrackMenu: some View {
        Menu {
            Section("音轨") {
                ForEach(model.audioTracks) { track in
                    Button {
                        model.selectAudio(track)
                    } label: {
                        if model.selectedAudioTrackID == track.id {
                            Label(track.title, systemImage: "checkmark")
                        } else {
                            Text(track.title)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "waveform")
                .font(.system(size: TwinFont.Size.title, weight: .medium))
                .foregroundStyle(TwinTheme.playerForeground)
                .frame(width: 30, height: 30)
                .onMediaHoverDisc()
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(audioHelp)
    }

    private var audioHelp: String {
        let title = model.audioTracks.first { $0.id == model.selectedAudioTrackID }?.title
        return title.map { "音轨：\($0)" } ?? "切换音轨"
    }

    private var subtitleHelp: String {
        guard model.subtitlesEnabled else { return "字幕已关闭，点击开启" }
        let title = model.subtitleTracks.first { $0.id == model.selectedSubtitleTrackID }?.title
        return title.map { "字幕：\($0)，点击切换" } ?? "字幕已开启，点击切换"
    }
}

/// 播放器顶部居中的标题与画质状态。
struct PlayerTopBar: View {
    let title: String
    let status: String
    /// 标题区最大宽度（随播放器宽度变化）；超出时标题循环滚动。
    var maxTitleWidth: CGFloat = 420
    /// 内嵌播放器里随播放器宽度缩小（不放大）；全屏不缩放。
    var chromeScale: ChromeScale? = nil

    var body: some View { content.chromeScaled(chromeScale) }

    @ViewBuilder private var content: some View {
        HStack(spacing: TwinSpacing.sPlus) {
            if !title.isEmpty {
                MarqueeText(text: title, maxWidth: maxTitleWidth)
            }
        }
        .foregroundStyle(TwinTheme.playerForeground)
        .padding(.horizontal, TwinSpacing.mPlus)
        .frame(height: 32)
        .playerGlass(in: Capsule(), tint: TwinTheme.playerGlassTint)
        .twinShadow(.floating)
    }
}

/// 顶栏只放标题：清晰度、HDR、杜比、编码等已在控制条的清晰度按钮和简介卡片里显示，不再重复。
/// （status 参数保留给调用方，不再显示。）

/// 画面右上角的实时网络速率，数据来自播放器访问日志。
struct PlayerNetworkBadge: View {
    let model: PlaybackControlsModel
    /// 内嵌播放器里随播放器宽度缩小（不放大）；全屏不缩放。
    var chromeScale: ChromeScale? = nil

    var body: some View { content.chromeScaled(chromeScale) }

    @ViewBuilder private var content: some View {
        if !model.networkRateText.isEmpty {
            HStack(spacing: 5) {
                Image(systemName: "wifi")
                    .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                Text(model.networkRateText)
                    .font(.system(size: TwinFont.Size.caption, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(TwinTheme.playerForeground)
            .padding(.horizontal, TwinSpacing.sPlus)
            .frame(height: 32)
            .playerGlass(in: Capsule(), tint: TwinTheme.playerGlassTint)
            .twinShadow(.floating)
        }
    }
}

/// 播放器左上角的返回与画中画；与顶部标题、右上角网速共用同一条水平基准线。
struct PlayerTopLeadingControls: View {
    let model: PlaybackControlsModel
    /// 没有回调时不画返回键（应用内小窗自己有展开和关闭）。
    var onBack: (() -> Void)?
    let onPictureInPicture: () -> Void
    /// 内嵌播放器里随播放器宽度缩小（不放大）；全屏不缩放。
    var chromeScale: ChromeScale? = nil
    @State private var hovering = false

    var body: some View { content.chromeScaled(chromeScale) }

    @ViewBuilder private var content: some View {
        if onBack != nil || model.pictureInPictureAvailable {
            controls
        }
    }

    private var controls: some View {
        HStack(spacing: 2) {
            if let onBack {
                topButton("chevron.left", help: "返回（Esc）", action: onBack)
            }
            if model.pictureInPictureAvailable {
                Button(action: onPictureInPicture) {
                    Image(systemName: model.pictureInPictureActive ? "pip.exit" : "pip.enter")
                        .font(TwinFont.sectionTitle)
                        .foregroundStyle(Color.white)
                        .frame(width: 30, height: 28)
                        .onMediaHoverDisc(diameter: 26, visible: !model.pictureInPictureActive)
                        .onMediaAccentCircle(active: model.pictureInPictureActive, accent: TwinTheme.bilibili, diameter: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.twinIcon)
                .help(model.pictureInPictureActive ? "关闭画中画" : "画中画并切到后台")
            }
        }
        .padding(.horizontal, 2)
        .frame(height: 32)
        .foregroundStyle(TwinTheme.playerForeground)
        .playerGlass(
            in: Capsule(),
            interactive: true,
            tint: TwinTheme.playerGlassTint,
            hovered: hovering)
        .twinShadow(.floating)
        .onHover { hovering = $0 }
        .animation(TwinMotion.osdReveal, value: hovering)
    }

    private func topButton(_ image: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(TwinFont.sectionTitle)
                .frame(width: 30, height: 28)
                .onMediaHoverDisc(diameter: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.twinIcon)
        .twinIconLabel(help)
    }
}

/// 画面右侧的快捷工具，保持竖向窄条，不遮挡主要画面。
struct PlayerUtilityBar: View {
    let model: PlaybackControlsModel
    let onOpenSettings: (() -> Void)?
    let onShowPlaylist: (() -> Void)?
    var stream: PlayerModel?
    /// 内嵌播放器里随播放器宽度缩小（不放大）；全屏不缩放。
    var chromeScale: ChromeScale? = nil
    @State private var showPanel = false
    @State private var showGIFPopover = false
    @State private var hovering = false

    var body: some View { content.chromeScaled(chromeScale) }

    @ViewBuilder private var content: some View {
        VStack(spacing: 2) {
            utilityButton("camera", help: "截图（⌘⇧S）：保存到“图片/双台”并复制") { model.takeScreenshot() }
                .contextMenu {
                    Button("截图") { model.takeScreenshot() }
                    Toggle("截图包含弹幕", isOn: Binding(
                        get: { UserDefaults.standard.bool(forKey: PlaybackControlsModel.includeDanmakuKey) },
                        set: { UserDefaults.standard.set($0, forKey: PlaybackControlsModel.includeDanmakuKey) }))
                    Button("在访达中显示最近截图") { model.revealLastScreenshot() }
                        .disabled(model.lastScreenshotURL == nil)
                }
            gifButton
                .popover(isPresented: $showGIFPopover, arrowEdge: .leading) {
                    GIFMakerPopover(model: model) { showGIFPopover = false }
                }
            if let onShowPlaylist {
                utilityButton("list.bullet", help: "选集") { onShowPlaylist() }
            }
            // 统一的播放器设置面板（弹幕、画面），不离开播放器。
            utilityButton("slider.horizontal.3", help: "播放器设置（弹幕、画质增强）") { showPanel.toggle() }
                .popover(isPresented: $showPanel, arrowEdge: .leading) {
                    PlayerSettingsPanel(model: model, onOpenAppSettings: onOpenSettings, stream: stream)
                }
        }
        .padding(TwinSpacing.xs)
        .foregroundStyle(TwinTheme.playerForeground)
        .playerGlass(
            in: RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous),
            interactive: true,
            tint: TwinTheme.playerGlassTint,
            hovered: hovering)
        .twinShadow(.floating)
        .onHover { hovering = $0 }
        .animation(TwinMotion.osdReveal, value: hovering)
    }

    private var gifButton: some View {
        Button {
            if model.isRecordingGIF {
                model.stopGIFRecordingAndExport()
            } else {
                showGIFPopover.toggle()
            }
        } label: {
            Group {
                if model.isRecordingGIF {
                    VStack(spacing: 1) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: TwinFont.Size.body, weight: .semibold))
                            .foregroundStyle(TwinTheme.youtube)
                        Text(String(format: "%.0fs", model.gifElapsed))
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(TwinTheme.youtube)
                    }
                } else if model.isEncodingGIF {
                    ProgressView().controlSize(.mini).tint(TwinTheme.playerForeground)
                } else {
                    Image(systemName: "rectangle.stack.badge.play")
                        .font(.system(size: TwinFont.Size.large, weight: .medium))
                }
            }
            .frame(width: 30, height: 34)
            .onMediaHoverDisc()
            .contentShape(Rectangle())
        }
        .buttonStyle(.twinIcon)
        .disabled(model.isEncodingGIF)
        .twinIconLabel(model.isRecordingGIF ? "停止并生成 GIF（⌘⇧G）" : "制作 GIF（⌘⇧G）")
        .contextMenu {
            if model.isRecordingGIF {
                Button("停止并生成 GIF") { model.stopGIFRecordingAndExport() }
                Button("取消录制", role: .destructive) { model.cancelGIFRecording() }
            } else {
                Button("快速录制 GIF（⌘⇧G）") { model.toggleQuickGIF() }
                Button("在访达中显示最近 GIF") { model.revealLastGIF() }
                    .disabled(model.lastGIFURL == nil)
            }
        }
    }

    private func utilityButton(_ image: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.system(size: TwinFont.Size.large, weight: .medium))
                .frame(width: 30, height: 34)
                .onMediaHoverDisc()
                .contentShape(Rectangle())
        }
        .buttonStyle(.twinIcon)
        .twinIconLabel(help)
    }
}

/// 进度条：分段间隔、高能进度条（悬停时显示弹幕密度曲线）、片段色块（空降助手），
/// 悬停 / 拖动时在上方显示预览缩略图、时间与章节名。
/// 播放器的时间文字（B 站与 YouTube 控制条共用）。
struct PlayerTimeLabel: View {
    let seconds: Double
    var prefix = ""

    var body: some View {
        Text(prefix + TwinFormat.sec2Time(seconds.isFinite ? Int(seconds) : 0))
            .font(.system(size: TwinFont.Size.meta, weight: .medium, design: .monospaced))
            .foregroundStyle(TwinTheme.playerForeground)
            .frame(minWidth: 44)
    }
}

/// 右侧时长。点一下在总时长和剩余时间之间切换，和 QuickTime Player 一样。
struct PlayerDurationLabel: View {
    let current: Double
    let duration: Double
    @State private var remaining = false

    private var shown: Double {
        let total = duration.isFinite ? duration : 0
        let now = current.isFinite ? current : 0
        return remaining ? max(0, total - now) : total
    }

    var body: some View {
        Button {
            remaining.toggle()
        } label: {
            PlayerTimeLabel(seconds: shown, prefix: remaining ? "−" : "")
        }
        .buttonStyle(.plain)
        .help(remaining ? "显示总时长" : "显示剩余时间")
    }
}

/// 进度条悬停 / 拖动时的预览气泡定位状态（上报给控制条外层，避免被 Liquid Glass 裁切）。
struct SeekPreviewState: Equatable {
    var fraction: Double
    var isDragging: Bool
    var barWidth: CGFloat
}

/// 点播控制条的时间与进度行。
private struct PlaybackTimeRow: View {
    let model: PlaybackControlsModel
    let extras: SeekBarExtras
    var onPreviewChange: ((SeekPreviewState?) -> Void)? = nil

    var body: some View {
        HStack(spacing: TwinSpacing.m) {
            PlayerTimeLabel(seconds: model.currentTime)
            PlayerSeekBar(
                progress: model.duration > 0 ? model.currentTime / model.duration : 0,
                duration: model.duration,
                extras: extras,
                onPreviewChange: onPreviewChange,
                onScrub: { model.scrub(toFraction: $0) },
                onSeek: { model.finishScrub(toFraction: $0) })
            PlayerDurationLabel(current: model.currentTime, duration: model.duration)
        }
    }
}

struct PlayerSeekBar: View {
    let progress: Double
    var duration: Double = 0
    var extras = SeekBarExtras()
    var onPreviewChange: ((SeekPreviewState?) -> Void)? = nil
    /// 拖动过程中的粗跳转（关键帧跟手）。不传则只在松手时跳。
    var onScrub: ((Double) -> Void)? = nil
    let onSeek: (Double) -> Void

    @State private var dragProgress: Double?
    @State private var hoverFraction: Double?
    @State private var thumbVersion = 0
    /// 保留最近成功裁切的缩略图，跨越雪碧图分页加载时不闪烁回空白。
    @State private var lastThumb: CGImage?

    private var hasCurve: Bool { !extras.replayCurve.isEmpty || !extras.density.isEmpty }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let fraction = min(max(dragProgress ?? progress, 0), 1)
            let dragging = dragProgress != nil
            let active = hoverFraction != nil || dragging
            let knobSize: CGFloat = dragging ? 14 : (active ? 12 : 10)
            let curveHeight: CGFloat = active ? 22 : 12
            VStack(spacing: 0) {
                if hasCurve {
                    ZStack(alignment: .bottomLeading) {
                        if !extras.replayCurve.isEmpty {
                            smoothCurve(
                                values: extras.replayCurve,
                                width: width,
                                height: curveHeight,
                                topColor: Color.white.opacity(active ? 0.52 : 0.28),
                                bottomColor: Color.white.opacity(active ? 0.08 : 0.03),
                                strokeColor: Color.white.opacity(active ? 0.78 : 0.38))
                        }
                        if !extras.density.isEmpty {
                            smoothCurve(
                                values: extras.density,
                                width: width,
                                height: curveHeight,
                                topColor: TwinTheme.bilibili.opacity(active ? 0.62 : 0.34),
                                bottomColor: Color(rgb: 0xFF9F0A).opacity(active ? 0.16 : 0.05),
                                strokeColor: TwinTheme.bilibili.opacity(active ? 0.90 : 0.48))
                        }
                    }
                    .frame(width: width, height: curveHeight, alignment: .bottomLeading)
                    .allowsHitTesting(false)
                }
                ZStack(alignment: .leading) {
                    PlayerGroove()
                        .frame(height: active ? 6 : 4)
                    segmentMarks(width: width)
                    Capsule()
                        .fill(PlayerGroove.played)
                        .frame(width: max(0, width * fraction), height: active ? 6 : 4)
                    chapterGaps(width: width)
                    PlayerKnob(size: knobSize, lifted: dragging)
                        .offset(x: max(0, min(width - knobSize, width * fraction - knobSize / 2)))
                }
                .frame(height: 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .overlay(alignment: .bottomLeading) {
                if onPreviewChange == nil, let previewFraction = dragProgress ?? hoverFraction, duration > 0 {
                    let bubbleWidth: CGFloat = extras.shots != nil ? 184 : 132
                    let x = min(max(width * previewFraction - bubbleWidth / 2, -TwinSpacing.s), width - bubbleWidth + TwinSpacing.s)
                    SeekPreviewBubble(
                        fraction: previewFraction,
                        progress: progress,
                        duration: duration,
                        isDragging: dragging,
                        extras: extras,
                        thumbVersion: $thumbVersion,
                        lastThumb: $lastThumb)
                    .offset(x: x, y: -30)
                    .allowsHitTesting(false)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let f = min(max(p.x / width, 0), 1)
                    hoverFraction = f
                    if dragProgress == nil {
                        onPreviewChange?(SeekPreviewState(fraction: f, isDragging: false, barWidth: width))
                    }
                case .ended:
                    hoverFraction = nil
                    if dragProgress == nil { onPreviewChange?(nil) }
                }
            }
            // 使用 highPriorityGesture 防止与外层可拖动控制条手势冲突，点击/拖动任意位置即刻响应。
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let f = min(max(value.location.x / width, 0), 1)
                        dragProgress = f
                        onPreviewChange?(SeekPreviewState(fraction: f, isDragging: true, barWidth: width))
                        onScrub?(f)
                    }
                    .onEnded { value in
                        let target = min(max(value.location.x / width, 0), 1)
                        dragProgress = nil
                        if let hoverFraction {
                            onPreviewChange?(SeekPreviewState(fraction: hoverFraction, isDragging: false, barWidth: width))
                        } else {
                            onPreviewChange?(nil)
                        }
                        onSeek(target)
                    }
            )
            .animation(TwinMotion.hover, value: active)
        }
        .frame(height: hasCurve ? 34 : 24)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(min(max(progress, 0), 1) * 100))%")
    }

    /// 章节分界：在进度条上切出 2pt 的缝。
    private func chapterGaps(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            ForEach(Array(extras.chapters.dropFirst().enumerated()), id: \.offset) { _, c in
                if duration > 0 {
                    Rectangle()
                        .fill(TwinTheme.scrim)
                        .frame(width: 2, height: 8)
                        .offset(x: width * c.from / duration - 1)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// 片段色块（空降助手等）。
    private func segmentMarks(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            ForEach(Array(extras.segments.enumerated()), id: \.offset) { _, seg in
                if duration > 0 {
                    Capsule()
                        .fill(Color(rgb: seg.color).opacity(0.9))
                        .frame(width: max(2, width * (seg.to - seg.from) / duration), height: 4)
                        .offset(x: width * seg.from / duration)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// 平滑二次贝塞尔曲线面积图（正坐标 0...height，避免 0 高度框裁切或塌缩渐变）。
    private func smoothCurve(
        values: [Double],
        width: CGFloat,
        height: CGFloat,
        topColor: Color,
        bottomColor: Color,
        strokeColor: Color
    ) -> some View {
        let count = values.count
        guard count >= 2, height > 0 else { return AnyView(EmptyView()) }
        let points: [CGPoint] = values.enumerated().map { idx, val in
            let x = width * CGFloat(idx) / CGFloat(count - 1)
            let clamped = CGFloat(min(max(val, 0), 1))
            let y = height * (1 - clamped)
            return CGPoint(x: x, y: y)
        }
        let linePath = Path { path in
            path.move(to: points[0])
            for i in 1..<points.count {
                let prev = points[i - 1]
                let curr = points[i]
                let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
                path.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last { path.addLine(to: last) }
        }
        var fillPath = linePath
        fillPath.addLine(to: CGPoint(x: width, y: height))
        fillPath.addLine(to: CGPoint(x: 0, y: height))
        fillPath.closeSubpath()

        return AnyView(
            ZStack(alignment: .topLeading) {
                fillPath.fill(
                    LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom))
                linePath.stroke(strokeColor, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .allowsHitTesting(false)
        )
    }
}

/// 独立预览气泡：渲染在玻璃控制条外层，绝不被 macOS Liquid Glass 裁切。
struct SeekPreviewBubble: View {
    let fraction: Double
    let progress: Double
    let duration: Double
    let isDragging: Bool
    let extras: SeekBarExtras
    @Binding var thumbVersion: Int
    @Binding var lastThumb: CGImage?

    var body: some View {
        let seconds = fraction * duration
        let currentSeconds = progress * duration
        let delta = Int((seconds - currentSeconds).rounded())
        let chapter = extras.chapter(at: seconds)
        let heat = extras.heatIntensity(at: seconds, duration: duration)
        let hasShots = extras.shots != nil
        let thumb: CGImage? = extras.shots.flatMap {
            _ = thumbVersion
            if let img = VideoShotCache.shared.thumbnailCGImage($0, at: seconds, duration: duration, onLoad: { thumbVersion += 1 }) {
                Task { @MainActor in if lastThumb !== img { lastThumb = img } }
                return img
            }
            return lastThumb
        }
        let bubbleWidth: CGFloat = hasShots ? 184 : 132
        VStack(spacing: TwinSpacing.xs) {
            if hasShots {
                ZStack {
                    RoundedRectangle(cornerRadius: TwinRadius.small, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                    if let thumb {
                        Image(decorative: thumb, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 176, height: 99)
                    } else {
                        ProgressView().controlSize(.mini).tint(.white.opacity(0.6))
                    }
                }
                .frame(width: 176, height: 99)
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.small, style: .continuous))
            }
            if let heat, heat.score >= 0.78 {
                HStack(spacing: 3) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: TwinFont.Size.micro, weight: .bold))
                        .foregroundStyle(Color(rgb: 0xFF9F0A))
                    Text(heat.label)
                        .font(.system(size: TwinFont.Size.micro, weight: .semibold))
                }
                .padding(.horizontal, 6)
                .frame(height: 18)
                .twinCapsule(.onMedia)
            }
            if let chapter, !chapter.title.isEmpty {
                Text(chapter.title).font(.system(size: TwinFont.Size.caption, weight: .semibold)).lineLimit(1)
            }
            HStack(spacing: TwinSpacing.xs) {
                Text(TwinFormat.sec2Time(Int(seconds)))
                    .font(.system(size: TwinFont.Size.caption, weight: .semibold, design: .monospaced))
                if isDragging, abs(delta) >= 1 {
                    Text(delta > 0 ? "+\(TwinFormat.sec2Time(delta))" : "-\(TwinFormat.sec2Time(-delta))")
                        .font(.system(size: TwinFont.Size.micro, weight: .medium, design: .monospaced))
                        .foregroundStyle(TwinTheme.playerSecondaryText)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(TwinSpacing.xs)
        .frame(width: bubbleWidth)
        .background(TwinTheme.scrimStrong, in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous)
                .fill(TwinFinish.sheen(0.12, reach: 0.5))
                .allowsHitTesting(false))
        .overlay(
            RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous)
                .strokeBorder(TwinFinish.rim(top: 0.28, bottom: 0.06), lineWidth: 0.75))
        .twinShadow(.floating)
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// 进度条和音量条的凹槽。槽身保持半透，YouTube 垫在后面的缓冲条还能透出来。
private struct PlayerGroove: View {
    static let played = LinearGradient(
        colors: [Color.white.opacity(0.96), Color.white.opacity(0.78)],
        startPoint: .top, endPoint: .bottom)

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.16))
            .overlay(
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.32), Color.black.opacity(0.38)],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.6))
    }
}

/// 旋钮：顶光、细边、贴着轨道的接触阴影。
private struct PlayerKnob: View {
    var size: CGFloat
    var lifted: Bool

    var body: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: [Color.white, Color(white: 0.88)],
                    startPoint: .top, endPoint: .bottom))
            .overlay(
                Circle().strokeBorder(
                    LinearGradient(
                        colors: [Color.white, Color.black.opacity(0.18)],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.6))
            .shadow(color: .black.opacity(lifted ? 0.46 : 0.30), radius: lifted ? 3 : 1.5, y: lifted ? 1 : 0.5)
            .frame(width: size, height: size)
    }
}

struct PlayerVolumeSlider: View {
    let volume: Double
    let onSet: (Double) -> Void
    @State private var dragVolume: Double?
    @State private var hovering = false

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let fraction = min(max(dragVolume ?? volume, 0), 1)
            let active = hovering || dragVolume != nil
            let knobSize: CGFloat = dragVolume != nil ? 13 : (active ? 11 : 9)
            ZStack(alignment: .leading) {
                PlayerGroove()
                    .frame(height: active ? 6 : 4)
                Capsule()
                    .fill(PlayerGroove.played)
                    .frame(width: max(0, width * fraction), height: active ? 6 : 4)
                PlayerKnob(size: knobSize, lifted: dragVolume != nil)
                    .offset(x: max(0, min(width - knobSize, width * fraction - knobSize / 2)))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                if dragVolume != nil {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: TwinFont.Size.micro, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .twinCapsule(.onMedia)
                        .offset(y: -24)
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovering = $0 }
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let next = min(max(value.location.x / width, 0), 1)
                        dragVolume = next
                        onSet(next)
                    }
                    .onEnded { value in
                        let next = min(max(value.location.x / width, 0), 1)
                        dragVolume = nil
                        onSet(next)
                    }
            )
            .animation(TwinMotion.hover, value: active)
        }
        .frame(height: 24)
        .accessibilityLabel("音量")
        .accessibilityValue("\(Int(min(max(volume, 0), 1) * 100))%")
    }
}


/// 播放器正在显示 HDR / 杜比视界画面。全局只有一个在播的播放器，内嵌与全屏控件都读它。
@MainActor
@Observable
final class PlayerHDRState {
    static let shared = PlayerHDRState()
    static let changed = Notification.Name("TwinPlayerHDRStateChanged")
    var active = false {
        didSet {
            if active != oldValue { NotificationCenter.default.post(name: Self.changed, object: nil) }
            if !active { mapping = "" }
        }
    }
    /// 屏幕此刻可用的峰值亮度（nit，按参考白与 EDR 余量算），渲染时更新。
    @ObservationIgnored var displayPeak = 0
    /// 当前色调映射用的元数据（例如“杜比视界动态元数据 · 镜头峰值 1000 nit”），每 0.5 秒最多更新一次。
    private(set) var mapping = ""
    @ObservationIgnored private var lastReport = Date.distantPast

    func report(source: String, meta: HDRSceneMetadata?) {
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.5 else { return }
        lastReport = now
        var text = source
        if displayPeak > 0 { text += " · 屏幕可用 \(displayPeak) nit" }
        if let meta {
            let peak = Int(HDRMetalRenderer.pqEOTF(meta.maxPQ).rounded())
            let avg = HDRMetalRenderer.pqEOTF(meta.avgPQ)
            text += " · 镜头峰值 \(peak) nit · 平均 \(avg < 10 ? String(format: "%.1f", avg) : String(Int(avg.rounded()))) nit"
            if !meta.trims.isEmpty { text += " · L2 修饰 \(meta.trims.count) 组" }
        }
        if text != mapping { mapping = text }
    }
}

extension View {
    /// 播放器控件的底板：平时用高光液态玻璃；播放 HDR 时改用不采样背景的半透明深色底。
    /// 玻璃效果要对下面的画面做模糊采样，系统会把整块 HDR 画面按 SDR 合成并截断高光，导致画面发白过曝。
    func playerGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false,
        tint: Color? = nil,
        hovered: Bool = false
    ) -> some View {
        modifier(PlayerGlassModifier(shape: shape, interactive: interactive, tint: tint, hovered: hovered))
    }
}

private struct PlayerGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    let hovered: Bool
    @State private var hdr = PlayerHDRState.shared

    func body(content: Content) -> some View {
        if hdr.active {
            // 实色遮罩加顶光，不采样画面：玻璃采样会把 HDR 按 SDR 截断。
            content
                .background {
                    ZStack {
                        shape.fill(TwinTheme.scrim)
                        shape.fill(TwinFinish.sheen(hovered ? 0.20 : 0.14, reach: 0.55))
                    }
                    .allowsHitTesting(false)
                }
                .overlay(
                    shape.strokeBorder(
                        TwinFinish.rim(top: hovered ? 0.42 : 0.32, bottom: hovered ? 0.12 : 0.06),
                        lineWidth: 0.75)
                        .allowsHitTesting(false))
                .environment(\.colorScheme, .dark)
        } else {
            let accent = (tint == TwinTheme.playerGlassTint) ? nil : tint
            content.twinSpecularGlass(
                in: shape,
                accent: accent,
                hovered: hovered,
                interactive: interactive,
                onMedia: true)
        }
    }
}


/// 控制条上的倍速菜单：常用倍速 + 自定义（滑块）。不是 1× 时用粉色标出。
struct SpeedMenuButton: View {
    let model: PlaybackControlsModel
    @State private var showCustom = false
    @State private var custom = 1.0

    static let presets: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2, 3]

    var body: some View {
        Menu {
            Section("播放速度") {
                ForEach(Self.presets, id: \.self) { rate in
                    Button {
                        model.setRate(rate)
                    } label: {
                        if abs(model.playbackRate - rate) < 0.001 {
                            Label(Self.title(rate), systemImage: "checkmark")
                        } else {
                            Text(Self.title(rate))
                        }
                    }
                }
            }
            Divider()
            Button(Self.presets.contains(where: { abs($0 - model.playbackRate) < 0.001 })
                ? "自定义…" : "自定义（当前 \(Self.title(model.playbackRate))）…") {
                custom = model.playbackRate
                showCustom = true
            }
            Text("按住 → 键临时 \(Self.title(PlayerPreferences.holdRate)) 加速")
        } label: {
            Text(Self.title(model.playbackRate))
                .font(.system(size: TwinFont.Size.small, weight: .semibold, design: .rounded))
                .foregroundStyle(model.playbackRate == 1 ? TwinTheme.playerForeground : Color.white)
                .padding(.horizontal, 6)
                .frame(minWidth: 40, minHeight: 26)
                .twinHoverPill(accent: TwinTheme.bilibili, active: model.playbackRate != 1, onMedia: true)
                .frame(minHeight: 30)
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("播放速度 \(Self.title(model.playbackRate))")
        .popover(isPresented: $showCustom, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
                HStack {
                    Text("自定义倍速").font(.system(size: TwinFont.Size.body, weight: .semibold))
                    Spacer()
                    Text(Self.title(custom)).font(.system(size: TwinFont.Size.body, weight: .bold, design: .rounded))
                        .foregroundStyle(TwinTheme.bilibili)
                }
                Slider(value: $custom, in: 0.25...4, step: 0.05) { Text("倍速") } onEditingChanged: { editing in
                    if !editing { model.setRate(custom) }
                }
                .labelsHidden()
                HStack {
                    Text("0.25×").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("1×") { custom = 1; model.setRate(1) }.controlSize(.small)
                    Spacer()
                    Text("4×").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(TwinSpacing.mPlus)
            .frame(width: 240)
        }
    }

    static func title(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}


/// 播放器浮层控件的缩放比例：播放器变窄时整体等比缩小，变宽时保持原尺寸（不放大）。
@MainActor
@Observable
final class ChromeScale {
    var value: CGFloat = 1

    /// 以 760pt 宽的播放器为原始尺寸，最小缩到 0.6。
    static func value(forPlayerWidth width: CGFloat) -> CGFloat {
        guard width > 0 else { return 1 }
        return min(1, max(0.6, width / 760))
    }
}

/// 让子视图按原尺寸布局、再整体缩放：报告给外面的尺寸也是缩放后的尺寸，点击区域随之缩放。
private struct ScaledChromeLayout: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let inner = ProposedViewSize(width: proposal.width.map { $0 / scale }, height: proposal.height.map { $0 / scale })
        let size = child.sizeThatFits(inner)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width / scale, height: bounds.height / scale))
    }
}

private struct ChromeScaledModifier: ViewModifier {
    let box: ChromeScale

    func body(content: Content) -> some View {
        let scale = box.value
        if abs(scale - 1) < 0.001 {
            content
        } else {
            ScaledChromeLayout(scale: scale) {
                content.scaleEffect(scale, anchor: .topLeading)
            }
        }
    }
}

extension View {
    @ViewBuilder
    func chromeScaled(_ box: ChromeScale?) -> some View {
        if let box { modifier(ChromeScaledModifier(box: box)) } else { self }
    }
}
