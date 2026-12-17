import SwiftUI

/// 清晰度 / 音质 / 编码的统一外观：每一档有固定的图标和颜色，播放器顶栏、控制条菜单、详情页统计里都用同一套。
struct QualityStyle: Equatable {
    let icon: String
    let color: Color
    /// 徽标文字（“8K”“DV”“ATMOS”…）；有时用描边小徽标代替 SF Symbol，风格统一、也不用任何商标图形。
    var badge: String? = nil
    /// 开源图标名（Support/Icons 下的 SVG）。
    var openIcon: String? = nil

    static let purple = Color(red: 0.66, green: 0.42, blue: 1)
    static let gold = Color(red: 1, green: 0.78, blue: 0.24)
    static let orange = Color(red: 1, green: 0.58, blue: 0.2)
    static let teal = Color(red: 0.25, green: 0.85, blue: 0.85)
    static let blue = Color(red: 0.38, green: 0.64, blue: 1)
    static let green = Color(red: 0.36, green: 0.82, blue: 0.52)
    static let grey = TwinTheme.playerSecondaryText

    /// 按清晰度 ID（B 站 qn）。
    static func quality(id: Int) -> QualityStyle {
        switch id {
        case 127: QualityStyle(icon: "8k.tv.fill", color: purple, badge: "8K", openIcon: "material-symbols-8k")
        case 126: QualityStyle(icon: "sparkles.tv.fill", color: teal, badge: "DV", openIcon: "mdi-dolby")
        case 125, 129: QualityStyle(icon: "sun.max.fill", color: orange, badge: "HDR", openIcon: "material-symbols-hdr-on")
        case 120: QualityStyle(icon: "4k.tv.fill", color: gold, badge: "4K", openIcon: "material-symbols-4k")
        // 1080P 一档（含 1080P60 / 1080P+）用 Full HD 图标，720P 用 HD，其下用 SD。
        case 116, 112, 80: QualityStyle(icon: "h.square.fill", color: blue, badge: "FHD", openIcon: "material-symbols-full-hd")
        case 74, 64: QualityStyle(icon: "h.square", color: green, badge: "HD", openIcon: "material-symbols-hd")
        default: QualityStyle(icon: "s.square", color: grey, badge: "SD", openIcon: "material-symbols-sd")
        }
    }

    /// 按显示名称（顶栏状态文字里的一段）。不是清晰度的返回 nil。
    static func quality(name: String) -> QualityStyle? {
        let n = name.uppercased()
        if n.contains("8K") { return quality(id: 127) }
        if n.contains("杜比视界") || n.contains("DOLBY VISION") { return quality(id: 126) }
        if n.contains("HDR") || n.contains("真彩") { return quality(id: 125) }
        if n.contains("4K") { return quality(id: 120) }
        if n.contains("1080P60") || n.contains("高帧率") { return quality(id: 116) }
        if n.contains("1080P+") || n.contains("高码率") { return quality(id: 112) }
        if n.contains("1080") { return quality(id: 80) }
        if n.contains("720P60") { return quality(id: 74) }
        if n.contains("720") { return quality(id: 64) }
        if n.contains("480") || n.contains("360") || n.contains("240") { return quality(id: 32) }
        return nil
    }

    /// 由清晰度名称推回 B 站的清晰度编号。
    static func qualityID(name: String) -> Int? {
        let n = name.uppercased()
        if n.contains("8K") { return 127 }
        if n.contains("杜比视界") || n.contains("DOLBY VISION") { return 126 }
        if n.contains("HDR") || n.contains("真彩") { return 125 }
        if n.contains("4K") { return 120 }
        if n.contains("1080P60") || n.contains("高帧率") { return 116 }
        if n.contains("1080P+") || n.contains("高码率") { return 112 }
        if n.contains("1080") { return 80 }
        if n.contains("720P60") { return 74 }
        if n.contains("720") { return 64 }
        if n.contains("480") { return 32 }
        if n.contains("360") { return 16 }
        return nil
    }

    static func audio(_ choice: PlaybackSession.AudioChoice) -> QualityStyle {
        switch choice {
        case .standard: QualityStyle(icon: "speaker.wave.2.fill", color: grey, openIcon: "mdi-surround-sound")
        case .hiRes: QualityStyle(icon: "hifispeaker.fill", color: gold, badge: "Hi-Res", openIcon: "material-symbols-high-res")
        case .dolby: QualityStyle(icon: "dot.radiowaves.left.and.right", color: teal, badge: "ATMOS", openIcon: "mdi-dolby")
        }
    }

    /// 顶栏状态里的一段 → 外观（分 P、清晰度、编码、音质、直播信息）。
    static func segment(_ text: String) -> QualityStyle {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("自动"), let inner = quality(name: t) {
            return QualityStyle(icon: "wand.and.stars", color: inner.color, openIcon: "material-symbols-auto-awesome")
        }
        if let q = quality(name: t) { return q }
        if t.contains("Hi-Res") { return audio(.hiRes) }
        if t.contains("全景声") { return audio(.dolby) }
        if ["AV1", "HEVC", "AVC", "MP4"].contains(t.uppercased()) { return QualityStyle(icon: "cpu", color: grey) }
        if t.range(of: #"^P\d+$"#, options: .regularExpression) != nil {
            return QualityStyle(icon: "list.number", color: grey, openIcon: "lucide-hash")
        }
        return QualityStyle(icon: "info.circle", color: grey)
    }
}

/// 一枚带图标和颜色的小胶囊。
struct QualityChip: View {
    let text: String
    let style: QualityStyle
    var emphasized = false
    /// 放在深色画面上（播放器浮层）还是普通页面上；中性灰在浅色页面上换成页面的灰色。
    var onDark = true

    /// 统一配色：清晰度（加重的那一枚）用 B 站粉，其余在画面上用白色、在页面上用灰色。
    private var color: Color {
        if emphasized { return TwinTheme.bilibili }
        return onDark ? TwinTheme.playerPrimaryText : TwinTheme.fontGrey
    }

    var body: some View {
        HStack(spacing: TwinSpacing.xs) {
            if let open = style.openIcon {
                OpenIcon(name: open, size: 14, fallback: style.icon)
            } else {
                Image(systemName: style.icon).font(.system(size: TwinFont.Size.tiny, weight: .bold))
            }
            Text(text).font(.system(size: TwinFont.Size.caption, weight: .semibold)).lineLimit(1)
        }
        // 画面上的清晰度胶囊用半透玻璃强调底配白字，融入玻璃控制条而不生硬。
        .foregroundStyle(emphasized && onDark ? Color.white : (emphasized ? TwinTheme.text(for: color) : color))
        .padding(.horizontal, 7)
        .frame(height: 20)
        .twinCapsule(emphasized && onDark ? .onMediaAccent(color) : .tinted(color))
        .fixedSize()
    }
}

/// 状态文字（“P1 · 1080P 高清 · AV1 · HDR”）拆成一排胶囊；清晰度那一枚加重。
struct QualityBadges: View {
    let status: String
    var onDark = true

    var body: some View {
        HStack(spacing: TwinSpacing.xs) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                let style = QualityStyle.segment(seg)
                QualityChip(
                    text: short(seg), style: style, emphasized: QualityStyle.quality(name: seg) != nil, onDark: onDark)
            }
        }
    }

    private var segments: [String] {
        status.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// “1080P 高清” → “1080P”，“自动（4K 超清）” → “自动 4K”。
    private func short(_ s: String) -> String {
        if s.hasPrefix("自动") {
            let inner = s.replacingOccurrences(of: "自动", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "（）() "))
            return "自动 " + PlayerModel.QualityOption.short(inner)
        }
        if QualityStyle.quality(name: s) != nil, let first = s.split(separator: " ").first {
            // “超清 4K”这类名字在前面的是中文描述，取带数字的那一段。
            let parts = s.split(separator: " ").map(String.init)
            return parts.first { $0.rangeOfCharacter(from: .decimalDigits) != nil } ?? String(first)
        }
        return s
    }
}

/// 超出宽度时匀速循环滚动的单行文字（两端渐隐）；放得下时静止。
struct MarqueeText: View {
    let text: String
    var font: Font = .system(size: TwinFont.Size.body, weight: .semibold)
    var maxWidth: CGFloat = 420
    @State private var textWidth: CGFloat = 0

    private let gap: CGFloat = 48
    private let speed: CGFloat = 32
    private let pause: Double = 2

    var body: some View {
        let overflow = textWidth > maxWidth + 0.5
        let width = textWidth == 0 ? maxWidth : min(textWidth, maxWidth)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !overflow)) { context in
            HStack(spacing: gap) {
                label
                if overflow { label }
            }
            .offset(x: overflow ? offset(at: context.date) : 0)
            .frame(width: width, alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
        .clipped()
        .mask {
            if overflow {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                        .init(color: .black, location: 0.94), .init(color: .clear, location: 1),
                    ], startPoint: .leading, endPoint: .trailing)
            } else {
                Rectangle()
            }
        }
        .background(alignment: .leading) {
            label.hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
        }
        .help(text)
    }

    private var label: some View {
        Text(text).font(font).lineLimit(1).fixedSize()
    }

    /// 每轮：停 2 秒，再匀速移动一个“文字 + 间隔”的宽度，接上第二份文字，看起来无缝循环。
    private func offset(at date: Date) -> CGFloat {
        let travel = textWidth + gap
        let cycle = pause + Double(travel / speed)
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        return t < pause ? 0 : -CGFloat(t - pause) * speed
    }
}

/// 控制条上的清晰度 / 音质菜单：按钮显示当前清晰度（带颜色），点开选择清晰度、Hi-Res 无损、杜比全景声。
struct StreamMenuButton: View {
    let stream: PlayerModel

    var body: some View {
        Menu {
            Section("清晰度") {
                Button {
                    stream.selectQuality(nil)
                } label: {
                    Label(stream.streamOptions.quality == nil ? "✓ 自动" : "自动", systemImage: "wand.and.stars")
                }
                ForEach(stream.qualityOptions) { option in
                    Button {
                        stream.selectQuality(option.id)
                    } label: {
                        menuLabel(
                            (stream.streamOptions.quality == option.id ? "✓ " : "") + Self.menuTitle(option),
                            style: QualityStyle.quality(id: option.id))
                    }
                }
            }
            if stream.hasHiRes || stream.hasDolbyAudio {
                Section("音质") {
                    ForEach(audioChoices, id: \.self) { choice in
                        Button {
                            stream.selectAudio(choice)
                        } label: {
                            menuLabel(
                                stream.activeAudio == choice ? "✓ \(choice.title)" : choice.title,
                                style: QualityStyle.audio(choice))
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: TwinSpacing.xs) {
                if stream.streamOptions.quality == nil {
                    Text("自动").font(.system(size: TwinFont.Size.tiny, weight: .semibold)).opacity(0.75)
                }
                // 分辨率图标：HDR / 杜比视界档按 4K 显示，再各加一个标志。
                OpenIcon(
                    name: [125, 126, 129].contains(playingID)
                        ? "material-symbols-4k" : (currentStyle.openIcon ?? "material-symbols-full-hd"),
                    size: 16, fallback: currentStyle.icon)
                Text(currentTitle).font(.system(size: TwinFont.Size.meta, weight: .bold, design: .rounded))
                if [125, 129].contains(playingID) {
                    OpenIcon(name: "material-symbols-hdr-on", size: 16, fallback: "sun.max.fill")
                } else if playingID == 126 {
                    // 杜比视界：杜比图标 + “Vision”，与杜比全景声区分开。
                    HStack(spacing: 1) {
                        OpenIcon(name: "mdi-dolby", size: 13, fallback: "sparkles.tv.fill")
                        Text("Vision").font(.system(size: TwinFont.Size.micro, weight: .heavy))
                    }
                }
                switch stream.activeAudio {
                case .hiRes:
                    OpenIcon(name: "material-symbols-high-res", size: 15, fallback: "hifispeaker.fill")
                case .dolby:
                    Text("Atmos").font(.system(size: TwinFont.Size.micro, weight: .heavy))
                case .standard:
                    EmptyView()
                }
            }
            // 控制条在画面上：半透玻璃强调胶囊配白字，与其他控制条激活态一致。
            .foregroundStyle(Color.white)
            .padding(.horizontal, TwinSpacing.s)
            .frame(height: 24)
            .twinCapsule(.onMediaAccent(TwinTheme.bilibili))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("清晰度与音质")
    }

    @ViewBuilder
    private func menuLabel(_ title: String, style: QualityStyle) -> some View {
        if let open = style.openIcon, let image = OpenIcon.image(named: open) {
            Label { Text(title) } icon: { Image(nsImage: image) }
        } else {
            Label(title, systemImage: style.icon)
        }
    }

    /// 菜单里分辨率在前：“高清 1080P+” → “1080P+  高清”。
    static func menuTitle(_ option: PlayerModel.QualityOption) -> String {
        let short = option.shortName
        let rest = option.name.replacingOccurrences(of: short, with: "").trimmingCharacters(in: .whitespaces)
        return rest.isEmpty || short == option.name ? option.name : "\(short)  \(rest)"
    }

    private var audioChoices: [PlaybackSession.AudioChoice] {
        [.standard] + (stream.hasHiRes ? [.hiRes] : []) + (stream.hasDolbyAudio ? [.dolby] : [])
    }

    /// 正在播放的清晰度（自动时是自动选中的那一档）。
    private var playingID: Int {
        if stream.playingQuality != 0 { return stream.playingQuality }
        if let q = stream.streamOptions.quality { return q }
        return QualityStyle.qualityID(name: stream.qualityName) ?? 80
    }

    private var currentStyle: QualityStyle { .quality(id: playingID) }

    /// 显示分辨率本身：8K / 4K / 1080P60 / 1080P+ / 1080P / 720P …（杜比视界、HDR 档显示其分辨率 + 标志）。
    private var currentTitle: String {
        switch playingID {
        case 126, 125, 129: return "4K"
        default: break
        }
        if let option = stream.qualityOptions.first(where: { $0.id == playingID }) { return option.shortName }
        return QualityOption.short(stream.qualityName)
    }

    private typealias QualityOption = PlayerModel.QualityOption
}


/// 描边小徽标：圆角矩形里一行粗体字（8K / 4K / HD / DV / HDR / Hi-Res / ATMOS）。
struct QualityBadgeMark: View {
    let text: String
    let color: Color
    var size: CGFloat = 8.5

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .tracking(text.count > 3 ? 0 : 0.3)
            .foregroundStyle(color)
            .padding(.horizontal, 3)
            .frame(height: size + 5)
            .overlay(RoundedRectangle(cornerRadius: TwinRadius.tiny, style: .continuous).stroke(color, lineWidth: 1.1))
            .fixedSize()
    }
}

/// 统一的画质偏好：清晰度、音质、HDR / 杜比视界、编码。控制条菜单、播放器设置面板、设置窗口共用这一份，
/// 都写同一组偏好键；有正在播放的视频（stream）时立即切换。
struct QualityPreferenceForm: View {
    var stream: PlayerModel?
    @AppStorage(PlayerModel.preferredQualityKey) private var quality = 0
    @AppStorage(PlayerModel.preferredAudioKey) private var audio = PlaybackSession.AudioChoice.standard.rawValue
    @AppStorage(AppSettings.Key.hdr) private var hdr = true
    @AppStorage(PlayerPreferences.hdrDisplayKey) private var hdrDisplay = "auto"
    @AppStorage(HDRVideoView.toneMappingKey) private var toneMapping = "dynamic"
    @State private var hdrState = PlayerHDRState.shared
    @AppStorage(PlaybackSession.codecPreferenceKey) private var codec = "auto"

    static let qualities: [(Int, String)] = [
        (0, "自动（最高）"), (127, "8K 超高清"), (126, "杜比视界"), (125, "HDR 真彩"), (120, "4K 超清"),
        (116, "1080P 60 帧"), (112, "1080P 高码率"), (80, "1080P 高清"), (64, "720P"), (32, "480P"),
    ]

    var body: some View {
        Picker("清晰度", selection: Binding(get: { quality }, set: { setQuality($0) })) {
            ForEach(Self.qualities, id: \.0) { id, name in
                Text(name).tag(id)
            }
        }
        Picker("音质", selection: Binding(get: { audio }, set: { setAudio($0) })) {
            ForEach(PlaybackSession.AudioChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
        Toggle(isOn: $hdr) {
            Text("HDR / 杜比视界")
            Text("清晰度为“自动”时，屏幕支持就用 HDR 档")
        }
        Picker(selection: $hdrDisplay) {
            Text("自动（推荐）").tag("auto")
            Text("柔和 HDR").tag("soft")
            Text("完整 HDR（按屏幕峰值）").tag("full")
            Text("转为普通画面（SDR）").tag("sdr")
            Text("交给系统处理").tag("system")
        } label: {
            Text("HDR 亮度")
            Text("自绘 HDR：按片源亮度映射到屏幕能力。自动＝窗口内普通画面、全屏完整 HDR")
        }
        Picker(selection: $toneMapping) {
            Text("动态（杜比视界元数据 / 逐帧测光）").tag("dynamic")
            Text("静态（MaxCLL + BT.2390）").tag("static")
        } label: {
            Text("HDR 映射")
            Text("杜比视界读取码流里每个镜头的亮度元数据（L1）与调色修饰（L2）；其他 HDR 片源逐帧测光")
        }
        if hdrState.active, !hdrState.mapping.isEmpty {
            Text(hdrState.mapping).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        Picker("视频编码", selection: $codec) {
            Text("自动（画质与码率最高）").tag("auto")
            Text("AV1").tag("av1")
            Text("HEVC").tag("hevc")
            Text("AVC").tag("avc")
        }
        Text("清晰度与音质是偏好：视频没有该档时取不高于它的最高档；Hi-Res、杜比全景声只在视频提供时生效。")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func setQuality(_ id: Int) {
        quality = id
        stream?.selectQuality(id == 0 ? nil : id)
    }

    private func setAudio(_ raw: String) {
        audio = raw
        if let choice = PlaybackSession.AudioChoice(rawValue: raw) { stream?.selectAudio(choice) }
    }
}


/// 视频页与直播页共用的数据小卡片：统一的中性配色，图标来自 Lucide。
struct StatTile: View {
    let icon: String
    let title: String
    let value: String
    var accent: Color = TwinTheme.bilibili

    var body: some View {
        HStack(spacing: TwinSpacing.sPlus) {
            OpenIcon(name: icon, size: 16)
                .foregroundStyle(TwinTheme.text(for: accent))
                .frame(width: 30, height: 30)
                .background(accent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(TwinFont.sectionTitle).monospacedDigit().lineLimit(1)
                    .textSelection(.enabled)
                Text(title).font(TwinFont.caption).foregroundStyle(TwinTheme.fontGrey).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TwinSpacing.sPlus).padding(.vertical, TwinSpacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .twinFrostedGlass(in: RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
    }
}


/// Anime4K 设置（与 AI 超分 / 插帧放在一起）：模式、质量、仅动画内容。
struct Anime4KSettingsRows: View {
    @AppStorage(Anime4K.modeKey) private var mode = Anime4K.Mode.off.rawValue
    @AppStorage(Anime4K.qualityKey) private var quality = "m"
    @AppStorage(Anime4K.animeOnlyKey) private var animeOnly = true

    var body: some View {
        Picker(selection: $mode) {
            ForEach(Anime4K.Mode.allCases) { Text($0.title).tag($0.rawValue) }
        } label: {
            Text("Anime4K 动画增强")
            Text("开源 Anime4K 着色器（MIT），线条修复与 2 倍放大；开启后代替 AI 超分 / 插帧，HDR 画面不处理")
        }
        if mode != Anime4K.Mode.off.rawValue {
            Picker("Anime4K 质量", selection: $quality) {
                Text("高质量（M）").tag("m")
                Text("省电（S）").tag("s")
            }
            Toggle("只对番剧和动画区视频启用", isOn: $animeOnly)
        }
    }
}
