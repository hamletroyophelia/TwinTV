import SwiftUI

/// 播放器设置面板（窄浮层）用的紧凑行：分组卡片、右侧显示当前值的菜单行、开关行。
/// 说明文字放在行下方的小字里，不塞进控件标签，避免在 320pt 宽的面板里被截断。

struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, TwinSpacing.xs)
            VStack(alignment: .leading, spacing: 0) { content }
                .twinSurface(radius: TwinRadius.cover, border: false)
        }
    }
}

/// 一行：左边标题（下面可带一行说明），右边是显示当前值的下拉菜单。
struct PanelMenuRow<Value: Hashable>: View {
    let title: String
    var caption: String?
    @Binding var selection: Value
    let options: [(Value, String)]
    var disabled = false

    var body: some View {
        HStack(alignment: .center, spacing: TwinSpacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TwinFont.body)
                if let caption {
                    Text(caption).font(.system(size: TwinFont.Size.caption)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Menu {
                ForEach(options, id: \.0) { value, name in
                    Button {
                        selection = value
                    } label: {
                        if value == selection { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                HStack(spacing: TwinSpacing.xs) {
                    Text(options.first { $0.0 == selection }?.1 ?? "—")
                        .font(.system(size: TwinFont.Size.small, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: TwinFont.Size.micro, weight: .semibold))
                }
                .foregroundStyle(disabled ? .secondary : .primary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .twinCapsule(.neutral)
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(disabled)
        }
        .padding(.horizontal, TwinSpacing.sPlus)
        .padding(.vertical, 7)
    }
}

/// 一行：左边标题与说明，右边小开关。
struct PanelToggleRow: View {
    let title: String
    var caption: String?
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        HStack(spacing: TwinSpacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TwinFont.body)
                if let caption {
                    Text(caption).font(.system(size: TwinFont.Size.caption)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .padding(.horizontal, TwinSpacing.sPlus)
        .padding(.vertical, 7)
        .opacity(disabled ? 0.45 : 1)
        .disabled(disabled)
    }
}

struct PanelDivider: View {
    var body: some View { Divider().padding(.leading, TwinSpacing.sPlus) }
}

/// 播放器面板的“画面”页：画质、HDR、增强三组。与设置窗口共用同一组偏好键。
struct VideoSettingsPane: View {
    var stream: PlayerModel?
    @AppStorage(PlaybackSession.codecPreferenceKey) private var codec = "auto"
    @AppStorage(PlayerPreferences.videoGravityKey) private var videoGravity = PlayerPreferences.VideoGravityMode.aspect.rawValue
    @AppStorage(PlayerPreferences.videoMirrorKey) private var videoMirror = false
    @AppStorage(PlayerPreferences.videoRotationKey) private var videoRotation = 0
    @AppStorage(AppSettings.Key.hdr) private var hdr = true
    @AppStorage(PlayerPreferences.hdrDisplayKey) private var hdrDisplay = "auto"
    @AppStorage(HDRVideoView.toneMappingKey) private var toneMapping = "dynamic"
    @State private var hdrState = PlayerHDRState.shared
    @AppStorage(EnhanceSettings.superResolutionKey) private var superResolution = false
    @AppStorage(EnhanceSettings.interpolationKey) private var interpolation = false
    @AppStorage(Anime4K.modeKey) private var anime4k = Anime4K.Mode.off.rawValue
    @AppStorage(Anime4K.qualityKey) private var anime4kQuality = "m"
    @AppStorage(Anime4K.animeOnlyKey) private var animeOnly = true

    private var anime4kOn: Bool { anime4k != Anime4K.Mode.off.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.mPlus) {
            // macOS 屏幕显示能力实时提示（Retina 倍率、ProMotion 刷新率、EDR 亮度空间）
            HStack(spacing: TwinSpacing.xs) {
                Image(systemName: "display")
                    .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                    .foregroundStyle(TwinTheme.bilibiliText)
                Text(FontSettings.displayCapabilitiesSummary())
                    .font(.system(size: TwinFont.Size.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, TwinSpacing.s)
            .padding(.vertical, TwinSpacing.xs)
            .twinCapsule(.neutral)

            // 清晰度与音质在控制条的清晰度按钮里选，这里不再重复。
            PanelSection(title: "HDR 与编码") {
                PanelToggleRow(title: "HDR / 杜比视界", caption: "自动清晰度时，屏幕支持就用 HDR 档", isOn: $hdr)
                PanelDivider()
                PanelMenuRow(
                    title: "HDR 亮度", caption: hdrCaption, selection: $hdrDisplay,
                    options: [
                        ("auto", "自动"), ("soft", "柔和"), ("full", "完整 HDR"), ("sdr", "普通画面"), ("system", "交给系统"),
                    ])
                PanelDivider()
                PanelMenuRow(
                    title: "HDR 映射",
                    caption: hdrState.active && !hdrState.mapping.isEmpty
                        ? hdrState.mapping : "杜比视界读镜头亮度元数据，其他 HDR 逐帧测光",
                    selection: $toneMapping,
                    options: [("dynamic", "动态"), ("static", "静态")])
                PanelDivider()
                PanelMenuRow(
                    title: "画面比例", caption: "21:9 超宽片源或刘海屏可切换为铺满裁剪",
                    selection: $videoGravity,
                    options: PlayerPreferences.VideoGravityMode.allCases.map { ($0.rawValue, $0.title) })
                PanelDivider()
                HStack(spacing: TwinSpacing.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("镜像与旋转").font(TwinFont.body)
                        Text(PlayerPreferences.VideoTransform(isMirrored: videoMirror, rotationDegrees: videoRotation).summary)
                            .font(.system(size: TwinFont.Size.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Button {
                        videoMirror.toggle()
                    } label: {
                        Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                            .font(.system(size: TwinFont.Size.small, weight: .medium))
                            .foregroundStyle(videoMirror ? TwinTheme.bilibiliText : .primary)
                            .frame(width: 28, height: 24)
                            .twinCapsule(videoMirror ? .tinted(TwinTheme.bilibili) : .neutral)
                    }
                    .buttonStyle(.twinPress)
                    .help("水平镜像翻转")
                    Button {
                        videoRotation = (videoRotation + 90) % 360
                    } label: {
                        Image(systemName: "rotate.right")
                            .font(.system(size: TwinFont.Size.small, weight: .medium))
                            .foregroundStyle(videoRotation != 0 ? TwinTheme.bilibiliText : .primary)
                            .frame(width: 28, height: 24)
                            .twinCapsule(videoRotation != 0 ? .tinted(TwinTheme.bilibili) : .neutral)
                    }
                    .buttonStyle(.twinPress)
                    .help("顺时针旋转 90°")
                    if videoMirror || videoRotation != 0 {
                        Button("还原") {
                            videoMirror = false
                            videoRotation = 0
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: TwinFont.Size.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, TwinSpacing.sPlus)
                .padding(.vertical, 7)
                PanelDivider()
                PanelMenuRow(
                    title: "视频编码", selection: $codec,
                    options: [("auto", "自动"), ("av1", "AV1"), ("hevc", "HEVC"), ("avc", "AVC")])
            }

            if let stream {
                PanelSection(title: "播放") {
                    PanelToggleRow(
                        title: "仅音频", caption: "只听声音，不下载画面（省流量、省电）",
                        isOn: Binding(get: { stream.audioOnly }, set: { stream.setAudioOnly($0) }))
                }
            }

            PanelSection(title: "画面增强") {
                PanelToggleRow(
                    title: "AI 超分", caption: "低清片源放大 2 倍（系统 ML）", isOn: $superResolution,
                    disabled: !EnhanceSettings.superResolutionSupported || anime4kOn)
                PanelDivider()
                PanelToggleRow(
                    title: "AI 插帧", caption: "30 帧及以下插成两倍帧率", isOn: $interpolation,
                    disabled: !EnhanceSettings.interpolationSupported || anime4kOn)
                PanelDivider()
                PanelMenuRow(
                    title: "Anime4K", caption: anime4kOn ? "开启时 AI 超分 / 插帧暂停" : "动画线条修复与放大（开源着色器）",
                    selection: $anime4k,
                    options: [("off", "关"), ("a", "A 修复+放大"), ("b", "B 柔和"), ("c", "C 仅放大")])
                if anime4kOn {
                    PanelDivider()
                    PanelMenuRow(
                        title: "Anime4K 质量", selection: $anime4kQuality, options: [("m", "高质量"), ("s", "省电")])
                    PanelDivider()
                    PanelToggleRow(title: "只对番剧和动画区启用", isOn: $animeOnly)
                }
            }
        }
    }

    private var hdrCaption: String {
        switch hdrDisplay {
        case "soft": "保留 HDR，亮度最多 2.5 倍"
        case "full": "按屏幕峰值，XDR 屏高光很亮"
        case "sdr": "映射成普通画面"
        case "system": "由 macOS 自行处理"
        default: "窗口内普通画面，全屏完整 HDR"
        }
    }
}
