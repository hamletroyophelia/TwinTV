import SwiftUI

/// 设置窗口（⌘, 或侧栏设置按钮）：左侧 8 个分类、右侧分组表单。
/// 按“要做什么”统一归类，同一个选项只出现一次；被关闭的平台自动隐藏对应分段。
struct SettingsView: View {
    enum Category: String, CaseIterable, Identifiable {
        case general, accounts, recommend, playback, quality, danmaku, controls, storage

        var id: String { rawValue }

        /// 兼容旧版保存的分类键（曾拆分的 subtitles / about 合并到 danmaku / general）。
        static func resolve(_ raw: String) -> Category {
            switch raw {
            case "subtitles": .danmaku
            case "about": .general
            default: Category(rawValue: raw) ?? .general
            }
        }

        var title: String {
            switch self {
            case .general: "通用"
            case .accounts: "账号"
            case .recommend: "推荐与内容"
            case .playback: "播放"
            case .quality: "画质与增强"
            case .danmaku: "弹幕与字幕"
            case .controls: "操作与快捷键"
            case .storage: "缓存与下载"
            }
        }

        var icon: String {
            switch self {
            case .general: "gearshape"
            case .accounts: "person.crop.circle"
            case .recommend: "sparkles"
            case .playback: "play.circle"
            case .quality: "wand.and.stars"
            case .danmaku: "captions.bubble"
            case .controls: "keyboard"
            case .storage: "internaldrive"
            }
        }
    }

    @AppStorage("settings.category") private var selected = Category.general.rawValue

    private var category: Category { Category.resolve(selected) }

    var body: some View {
        NavigationSplitView {
            List(Category.allCases, selection: Binding(get: { category }, set: { selected = ($0 ?? .general).rawValue })) { item in
                let isSelected = item == category
                Label {
                    Text(item.title)
                } icon: {
                    Image(systemName: item.icon)
                        .font(.system(size: TwinFont.Size.small, weight: .medium))
                        .foregroundStyle(isSelected ? TwinTheme.bilibiliText : TwinTheme.fontGrey)
                        .frame(width: 20, height: 20)
                }
                .tag(item)
            }
            .navigationSplitViewColumnWidth(184)
        } detail: {
            Group {
                switch category {
                case .general: GeneralSettingsPane()
                case .accounts: AccountsSettingsPane()
                case .recommend: RecommendSettingsPane()
                case .playback: PlaybackSettingsPane()
                case .quality: QualitySettingsPane()
                case .danmaku: DanmakuAndSubtitleSettingsPane()
                case .controls: ControlsSettingsPane()
                case .storage: StorageSettingsPane()
                }
            }
            .navigationTitle(category.title)
        }
        .toolbar(removing: .sidebarToggle)
        .frame(width: 780, height: 620)
    }
}

/// 两个平台共用的设置。
enum GeneralSettings {
    static let appearanceKey = "general.appearance"
    /// 平台开关：可以只用哔哩哔哩、只用 YouTube，或两个都用（至少保留一个）。
    static let bilibiliEnabledKey = "platform.bilibili"
    static let youtubeEnabledKey = "platform.youtube"
    static let launchSectionKey = "general.launchSection"
    /// 侧栏、顶栏的玻璃是否带当前平台的颜色。
    static let glassTintKey = "general.glassTint"

    static func colorScheme(for value: Int) -> ColorScheme? {
        switch value {
        case 1: .light
        case 2, TwinThemeMode.nightSetting: .dark
        default: nil
        }
    }
}

/// YouTube 播放器（官方嵌入播放器）的选项。
enum YouTubeSettings {
    static let captionsKey = "youtube.captions"
    static let hideAnnotationsKey = "youtube.hideAnnotations"
    static let languageKey = "youtube.language"
    static let adBlockKey = "youtube.adBlock"

    static var adBlockEnabled: Bool {
        UserDefaults.standard.bool(forKey: adBlockKey)
    }

    static func register() {
        UserDefaults.standard.register(defaults: [
            captionsKey: false, hideAnnotationsKey: true, languageKey: "zh-CN", adBlockKey: true,
        ])
    }

    /// 追加到 embed 地址后的参数。
    static var embedParameters: String {
        let d = UserDefaults.standard
        var parts = ["hl=\(d.string(forKey: languageKey) ?? "zh-CN")"]
        if d.bool(forKey: captionsKey) { parts.append("cc_load_policy=1") }
        if d.bool(forKey: hideAnnotationsKey) { parts.append("iv_load_policy=3") }
        return parts.joined(separator: "&")
    }
}

// MARK: - 共用设置行组件

/// 统一的文件夹选择行（截图目录、下载目录共用）。
private struct FolderPickerRow: View {
    let title: String
    let resolvedURL: URL
    @Binding var storedPath: String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: TwinSpacing.s) {
                Text(resolvedURL.path(percentEncoded: false))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button("选择…") { if let path = chooseFolder() { storedPath = path } }
                if !storedPath.isEmpty { Button("默认") { storedPath = "" } }
            }
        }
    }
}

/// 统一的多行规则输入框（弹幕屏蔽词、内容过滤关键词、屏蔽 UP 共用）。
private struct RuleEditorRow: View {
    let title: String
    let hint: String
    var height: CGFloat = 68
    var monospaced = true
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
            Text(title)
            TextEditor(text: $text)
                .font(monospaced ? .system(size: TwinFont.Size.small, design: .monospaced) : TwinFont.small)
                .frame(height: height)
                .scrollContentBackground(.hidden)
                .background(TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.small, style: .continuous))
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 选一个文件夹；取消返回 nil。
@MainActor
private func chooseFolder() -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = "选择"
    return panel.runModal() == .OK ? panel.url?.path(percentEncoded: false) : nil
}

// MARK: - 1. 通用

private struct GeneralSettingsPane: View {
    @AppStorage(GeneralSettings.appearanceKey) private var appearance = 0
    @AppStorage(GeneralSettings.launchSectionKey) private var launchSection = "home"
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true
    @AppStorage(GeneralSettings.glassTintKey) private var glassTint = true
    @AppStorage(TwinTextSize.settingKey) private var textSize = TwinTextSize.standard.rawValue
    @AppStorage("searchHistory") private var searchHistory = Data()

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $bilibiliOn) {
                    Label("哔哩哔哩", systemImage: "tv").foregroundStyle(TwinTheme.bilibiliText)
                }
                .disabled(bilibiliOn && !youtubeOn)
                Toggle(isOn: $youtubeOn) {
                    Label("YouTube", systemImage: "tv").foregroundStyle(TwinTheme.youtubeText)
                }
                .disabled(youtubeOn && !bilibiliOn)
            } header: {
                Text("使用的平台")
            } footer: {
                Text("关闭的平台会从侧栏、菜单和相关设置中隐藏；至少保留一个。").font(.caption).foregroundStyle(.secondary)
            }
            Section("外观") {
                Picker("外观", selection: $appearance) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                    Text("暗夜（纯黑）").tag(TwinThemeMode.nightSetting)
                }
                Picker(selection: $textSize) {
                    ForEach(TwinTextSize.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Text("文字大小")
                    Text("即时生效，不会中断正在播放的视频")
                }
                Toggle(isOn: $glassTint) {
                    Text("玻璃带平台色")
                    Text("侧栏和顶栏玻璃带一点当前平台的强调色")
                }
            }
            Section("启动与隐私") {
                Picker("启动时打开", selection: $launchSection) {
                    if bilibiliOn {
                        Text("哔哩哔哩 · 首页").tag("home")
                        Text("哔哩哔哩 · 动态").tag("dynamic")
                    }
                    if youtubeOn {
                        Text("YouTube · 首页").tag("ytHome")
                        Text("YouTube · 订阅").tag("ytSubscriptions")
                    }
                }
                Button(tr("wiliwili/setting/app/others/clear_history")) { searchHistory = Data() }
                    .disabled(searchHistory.isEmpty)
            }
            Section("关于") {
                HStack(spacing: TwinSpacing.m) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon).resizable().frame(width: 44, height: 44)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: TwinSpacing.s) {
                            Text("双台 TwinTV").font(TwinFont.sectionTitle)
                            if let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !ver.isEmpty {
                                Text(ver).font(TwinFont.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("哔哩哔哩与 YouTube 的 macOS 原生客户端 · 基于 wiliwili（GPL-3.0）")
                            .font(TwinFont.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, TwinSpacing.xs)
            }
            FontAndSubtitleSection()
        }
        .formStyle(.grouped)
        .onChange(of: bilibiliOn) { _, on in if !on, launchSection == "home" || launchSection == "dynamic" { launchSection = "ytHome" } }
        .onChange(of: youtubeOn) { _, on in if !on, launchSection == "ytHome" || launchSection == "ytSubscriptions" { launchSection = "home" } }
    }
}

// MARK: - 2. 账号

private struct AccountsSettingsPane: View {
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true
    @State private var account = AccountModel.shared
    @State private var youtube = YouTubeAccount.shared
    @State private var confirmYouTubeLogout = false

    var body: some View {
        Form {
            if bilibiliOn {
                Section("哔哩哔哩") {
                    if let user = account.user {
                        LabeledContent("当前账号", value: user.name)
                        Button("退出登录") { Task { await account.logout() } }
                    } else {
                        Text("未登录，可在“我的”页面扫码登录").foregroundStyle(.secondary)
                    }
                }
            }
            if youtubeOn {
                Section("YouTube") {
                    if youtube.isLoggedIn {
                        LabeledContent("Google 账号", value: youtube.sessionExpired ? "登录已过期" : "已登录")
                        Button("退出 YouTube 账号…") { confirmYouTubeLogout = true }
                        if youtube.sessionExpired { YouTubeBrowserLogin() }
                    } else {
                        YouTubeBrowserLogin()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("退出 YouTube 账号？", isPresented: $confirmYouTubeLogout) {
            Button("退出登录", role: .destructive) { Task { await youtube.logout() } }
        } message: {
            Text("退出后需要重新在浏览器登录并导入。")
        }
    }
}

// MARK: - 3. 推荐与内容

private struct RecommendSettingsPane: View {
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true
    @AppStorage(AppSettings.Key.removeAds) private var removeAds = true
    @AppStorage(InterestStore.collectKey) private var collect = true
    @AppStorage(RecTuning.diversityKey) private var diversity = true
    @AppStorage(RecTuning.freshKey) private var hideWatched = true
    @AppStorage(RecTuning.feedbackKey) private var learnFeedback = true
    @AppStorage(YouTubeSectionView.contentLanguageKey) private var youtubeLanguage = "auto"

    var body: some View {
        Form {
            Section {
                if bilibiliOn { RecommendModeRow(platform: .bilibili) }
                if youtubeOn { RecommendModeRow(platform: .youtube) }
            } header: {
                Text("推荐方式")
            } footer: {
                Text("也可在首页右上角“推荐调节”中切换预设频道、时期和强度。").font(.caption).foregroundStyle(.secondary)
            }
            Section("推荐算法") {
                Toggle(isOn: $diversity) {
                    Text("打散相同作者与来源")
                    Text("同一 UP 主 / 频道不连续出现，每页最多 3 个")
                }
                Toggle("不再推荐看过的视频", isOn: $hideWatched)
                Toggle(isOn: $learnFeedback) {
                    Text("从“不感兴趣”学习")
                    Text("卡片右键“不感兴趣”后降低相似内容与同作者权重")
                }
            }
            Section("兴趣画像（仅存本机）") {
                Toggle("记录观看兴趣", isOn: $collect)
                if bilibiliOn { InterestDataRow(platform: .bilibili) }
                if youtubeOn { InterestDataRow(platform: .youtube) }
            }
            if youtubeOn {
                Section("YouTube 首页分类") {
                    Picker("分类内容语言", selection: $youtubeLanguage) {
                        Text("跟随系统").tag("auto")
                        Text("中文").tag("zh")
                        Text("English").tag("en")
                        Text("日本語").tag("ja")
                    }
                }
            }
            Section("广告") {
                Toggle(isOn: $removeAds) {
                    Text("去除广告与推广")
                    Text("隐藏广告卡片，播放仅走官方 CDN（不走 PCDN）")
                }
            }
            ContentFilterSection(youtubeOn: youtubeOn)
        }
        .formStyle(.grouped)
    }
}

private struct RecommendModeRow: View {
    let platform: RecPlatform
    @AppStorage private var mode: String

    init(platform: RecPlatform) {
        self.platform = platform
        _mode = AppStorage(wrappedValue: RecMode.official.rawValue, RecConfig.key("mode", platform))
    }

    var body: some View {
        Picker(platform.name, selection: $mode) {
            ForEach(RecMode.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
        }
    }
}

private struct InterestDataRow: View {
    let platform: RecPlatform
    @State private var count = 0
    @State private var disliked = 0
    @State private var confirm = false

    var body: some View {
        LabeledContent(platform.name) {
            HStack(spacing: TwinSpacing.s) {
                Text("\(count) 次观看" + (disliked > 0 ? " · \(disliked) 个不感兴趣" : "")).foregroundStyle(.secondary)
                Button("清除…") { confirm = true }.disabled(count == 0 && disliked == 0)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: InterestStore.didChange).receive(on: RunLoop.main)) { _ in reload() }
        .confirmationDialog("清除\(platform.name)的兴趣画像？", isPresented: $confirm) {
            Button("清除画像与“不感兴趣”记录", role: .destructive) {
                InterestStore.shared.clear(platform)
                RecFeedback.shared.clear(platform)
                reload()
            }
        } message: {
            Text("只删除这台 Mac 上的记录，不影响账号历史记录。")
        }
    }

    private func reload() {
        count = InterestStore.shared.profile(platform).total
        disliked = RecFeedback.shared.count(platform)
    }
}

// MARK: - 4. 播放

private struct PlaybackSettingsPane: View {
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true
    @AppStorage(AppSettings.Key.reportHistory) private var reportHistory = true
    @AppStorage(AppSettings.Key.playerStrategy) private var strategy = 0
    @AppStorage(AppSettings.Key.resumePlayback) private var resume = true
    @AppStorage(AppSettings.Key.skipClips) private var skipClips = true
    @AppStorage(PlayerPreferences.pipHidesAppKey) private var pipHidesApp = true
    @AppStorage(PlayerPreferences.chromeHideDelayKey) private var hideDelay = 2.5
    @AppStorage(YouTubeSettings.captionsKey) private var captions = false
    @AppStorage(YouTubeSettings.hideAnnotationsKey) private var hideAnnotations = true
    @AppStorage(YouTubeSettings.languageKey) private var language = "zh-CN"
    @AppStorage(YouTubeSettings.adBlockKey) private var youtubeAdBlock = true
    @AppStorage(PlayerPreferences.screenshotFolderKey) private var folderPath = ""
    @AppStorage(PlayerPreferences.screenshotFormatKey) private var format = "png"
    @AppStorage(PlayerPreferences.screenshotCopyKey) private var copyShot = true
    @AppStorage(PlaybackControlsModel.includeDanmakuKey) private var shotDanmaku = false

    var body: some View {
        Form {
            Section("播放方式") {
                Picker("播放结束后（全平台共用）", selection: $strategy) {
                    ForEach(PlayStrategy.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                Picker("控件自动隐藏", selection: $hideDelay) {
                    Text("1.5 秒").tag(1.5)
                    Text("2.5 秒").tag(2.5)
                    Text("4 秒").tag(4.0)
                    Text("不自动隐藏").tag(0.0)
                }
                Toggle("开始画中画时隐藏应用窗口", isOn: $pipHidesApp)
            }
            if bilibiliOn {
                Section("哔哩哔哩") {
                    Toggle("断点续播（登录后从上次位置继续）", isOn: $resume)
                    Toggle(tr("wiliwili/player/setting/common/skip_opening_credits"), isOn: $skipClips)
                    Toggle(tr("wiliwili/setting/app/playback/report"), isOn: $reportHistory)
                }
            }
            if youtubeOn {
                Section {
                    Toggle(isOn: $youtubeAdBlock) {
                        Text("屏蔽 YouTube 广告")
                        Text("拦截广告域名、隐藏浮层横幅并自动快进跳过贴片广告")
                    }
                    Toggle("默认显示字幕", isOn: $captions)
                    Toggle("隐藏视频注释卡片", isOn: $hideAnnotations)
                    Picker("播放器语言", selection: $language) {
                        Text("简体中文").tag("zh-CN")
                        Text("繁體中文").tag("zh-TW")
                        Text("English").tag("en")
                        Text("日本語").tag("ja")
                    }
                } header: {
                    Text("YouTube")
                } footer: {
                    Text("广告屏蔽与播放器参数对新打开的视频生效。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if bilibiliOn || youtubeOn {
                SponsorBlockSection()
            }
            if bilibiliOn {
                Section("截图") {
                    FolderPickerRow(title: "保存位置", resolvedURL: PlayerPreferences.screenshotFolder, storedPath: $folderPath)
                    Picker("格式", selection: $format) {
                        Text("PNG（无损）").tag("png")
                        Text("JPEG（体积小）").tag("jpeg")
                    }
                    Toggle("同时复制到剪贴板", isOn: $copyShot)
                    Toggle("包含弹幕", isOn: $shotDanmaku)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 5. 画质与增强

private struct QualitySettingsPane: View {
    @AppStorage(EnhanceSettings.superResolutionKey) private var superResolution = false
    @AppStorage(EnhanceSettings.interpolationKey) private var interpolation = false
    @AppStorage(RenderGovernor.throttleKey) private var throttle = true

    var body: some View {
        Form {
            Section("清晰度与编码（哔哩哔哩）") {
                QualityPreferenceForm()
            }
            Section {
                Toggle(isOn: $superResolution) {
                    Text("AI 超分")
                    Text("系统 ML 把低清片源放大 2 倍（需 macOS 26）")
                }
                .disabled(!EnhanceSettings.superResolutionSupported)
                Toggle(isOn: $interpolation) {
                    Text("AI 插帧")
                    Text("系统 ML 把 30 帧及以下视频插成两倍帧率（需 macOS 26）")
                }
                .disabled(!EnhanceSettings.interpolationSupported)
                Anime4KSettingsRows()
                Toggle(isOn: $throttle) {
                    Text("低电量或发热时自动暂停")
                    Text(pauseCaption)
                }
            } header: {
                Text("画质增强（哔哩哔哩播放器）")
            } footer: {
                Text("YouTube 使用官方嵌入播放器，清晰度在控制条中切换。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var pauseCaption: String {
        if let reason = RenderGovernor.enhancementPauseReason { return "当前：\(reason)。冷却恢复后自动继续" }
        return "低电量或设备发热严重时暂停画质增强并将弹幕降至 30 帧，发热恢复带 30 秒冷却防抖"
    }
}

// MARK: - 6. 弹幕与字幕（合并原“弹幕”与“字幕与翻译”，并纳入 YouTube 直播弹幕）

private struct DanmakuAndSubtitleSettingsPane: View {
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true
    @AppStorage(DanmakuSettings.Key.on) private var on = true
    @AppStorage(YouTubeDanmakuFeed.enabledKey) private var ytLiveDanmaku = true
    @AppStorage(DanmakuSettings.Key.area) private var area = 100.0
    @AppStorage(DanmakuSettings.Key.alpha) private var alpha = 80.0
    @AppStorage(DanmakuSettings.Key.fontSize) private var fontSize = 30.0
    @AppStorage(DanmakuSettings.Key.lineHeight) private var lineHeight = 120.0
    @AppStorage(DanmakuSettings.Key.speed) private var speed = 100.0
    @AppStorage(DanmakuSettings.Key.showTop) private var showTop = true
    @AppStorage(DanmakuSettings.Key.showBottom) private var showBottom = true
    @AppStorage(DanmakuSettings.Key.showScroll) private var showScroll = true
    @AppStorage(DanmakuSettings.Key.showColor) private var showColor = true
    @AppStorage(DanmakuSettings.Key.filterLevel) private var level = 1
    @AppStorage(DanmakuSettings.Key.blockWords) private var blockWords = ""
    @AppStorage(DanmakuSettings.Key.mergeRepeats) private var mergeRepeats = false
    @AppStorage(SubtitleTranslator.enabledKey) private var translateSubtitles = true
    @AppStorage(SubtitleTranslator.bilingualKey) private var bilingualSubtitles = true

    private func t(_ key: String) -> String { tr("wiliwili/player/danmaku/\(key)") }

    var body: some View {
        Form {
            Section("弹幕开关") {
                Toggle("显示弹幕（D）", isOn: $on)
                if youtubeOn {
                    Toggle(isOn: $ytLiveDanmaku) {
                        Text("YouTube 直播聊天显示成弹幕")
                        Text("样式、屏蔽词与下方弹幕设置共用")
                    }
                    .disabled(!on)
                }
            }
            Section("屏蔽与合并") {
                Toggle(isOn: $mergeRepeats) {
                    Text("合并重复弹幕")
                    Text("10 秒内相同弹幕合并为一条并标注“×N”")
                }
                RuleEditorRow(
                    title: "屏蔽词",
                    hint: "每行一条，包含即屏蔽；用 / 包起来是正则，例如 /^[哈h]{4,}$/。点播与直播均生效。",
                    height: 76,
                    text: $blockWords)
            }
            Section(t("style/header")) {
                Picker(t("style/area"), selection: $area) {
                    Text(t("style/area_1_4")).tag(25.0)
                    Text(t("style/area_2_4")).tag(50.0)
                    Text(t("style/area_3_4")).tag(75.0)
                    Text(t("style/area_4_4")).tag(100.0)
                }
                LabeledContent(t("style/alpha")) {
                    Slider(value: $alpha, in: 10...100, step: 5) { EmptyView() }.frame(width: 200)
                    Text("\(Int(alpha))%").monospacedDigit().frame(width: 40)
                }
                LabeledContent(t("style/fontsize")) {
                    Slider(value: $fontSize, in: 18...48, step: 1) { EmptyView() }.frame(width: 200)
                    Text("\(Int(fontSize))").monospacedDigit().frame(width: 40)
                }
                LabeledContent(t("style/line_height")) {
                    Slider(value: $lineHeight, in: 100...200, step: 10) { EmptyView() }.frame(width: 200)
                    Text("\(Int(lineHeight))%").monospacedDigit().frame(width: 40)
                }
                Picker(t("style/speed"), selection: $speed) {
                    Text(t("style/speed_slow_plus")).tag(150.0)
                    Text(t("style/speed_slow")).tag(125.0)
                    Text(t("style/speed_moderate")).tag(100.0)
                    Text(t("style/speed_fast")).tag(75.0)
                    Text(t("style/speed_fast_plus")).tag(50.0)
                }
            }
            Section(t("filter/header")) {
                Toggle(t("filter/top"), isOn: $showTop)
                Toggle(t("filter/bottom"), isOn: $showBottom)
                Toggle(t("filter/scroll"), isOn: $showScroll)
                Toggle(t("filter/color"), isOn: $showColor)
                Picker(t("filter/level"), selection: $level) {
                    ForEach(1...10, id: \.self) { Text("\($0)级").tag($0) }
                }
            }
            Section {
                Toggle("外语字幕自动翻译（本机离线）", isOn: $translateSubtitles)
                Toggle("同时提供双语字幕", isOn: $bilingualSubtitles).disabled(!translateSubtitles)
            } header: {
                Text("字幕翻译（哔哩哔哩 CC 字幕）")
            } footer: {
                Text("使用系统离线翻译，边播边翻不阻塞起播。YouTube 字幕翻译在播放器字幕菜单里切换。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("翻译语言包") {
                TranslationPacksSection()
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 7. 操作与快捷键

private struct ControlsSettingsPane: View {
    @AppStorage(PlayerPreferences.seekStepKey) private var seekStep = 10.0
    @AppStorage(PlayerPreferences.volumeStepKey) private var volumeStep = 0.05

    var body: some View {
        Form {
            Section("步长") {
                Picker("快进 / 快退", selection: $seekStep) {
                    ForEach([5.0, 10, 15, 30, 60], id: \.self) { Text("\(Int($0)) 秒").tag($0) }
                }
                Picker("音量步长", selection: $volumeStep) {
                    ForEach([0.02, 0.05, 0.1], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                }
            }
            Section {
                ForEach(PlayerPreferences.MouseTrigger.allCases) { trigger in
                    MouseActionPicker(trigger: trigger)
                }
            } header: {
                Text("鼠标操作")
            } footer: {
                Text("默认单击画面为“播放 / 暂停”，双击为“全屏 / 退出全屏”（与 QuickTime 相同），滚轮等其余为“无”；设置后对窗口与全屏均生效。").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ForEach(ShortcutCommand.allCases) { ShortcutRecorderRow(command: $0) }
                HStack {
                    Spacer()
                    Button("全部恢复默认") {
                        for cmd in ShortcutCommand.allCases {
                            UserDefaults.standard.set(cmd.defaultShortcut.storage, forKey: cmd.key)
                        }
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("快捷键")
            } footer: {
                Text("点“录制”后按下组合键，Esc 取消。无修饰键的快捷键仅在播放器打开且非输入状态生效。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 8. 缓存与下载

private struct StorageSettingsPane: View {
    @AppStorage(MediaCache.enabledKey) private var mediaCacheOn = true
    @AppStorage(MediaCache.limitKey) private var mediaLimit = 2048
    @AppStorage(PlayerPreferences.forwardBufferKey) private var forwardBuffer = 0.0
    @AppStorage(DownloadSettings.folderKey) private var downloadFolder = ""
    @AppStorage(DownloadSettings.qualityKey) private var downloadQuality = 80
    @AppStorage(DownloadSettings.concurrentKey) private var concurrent = 2
    @AppStorage(CDNPolicy.mirrorKey) private var mirror = CDNPolicy.defaultMirror
    @State private var mediaSize = "计算中…"
    @State private var imageSize = "计算中…"
    @State private var stats = ""
    @State private var downloads = DownloadManager.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $mediaCacheOn) {
                    Text("缓存播放过的片段")
                    Text("重看、回拖、再次打开同一视频直接读本地")
                }
                Picker("容量上限", selection: $mediaLimit) {
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                    Text("2 GB").tag(2048)
                    Text("5 GB").tag(5120)
                    Text("10 GB").tag(10240)
                    Text("20 GB").tag(20480)
                }
                .disabled(!mediaCacheOn)
                LabeledContent("已用") {
                    HStack(spacing: TwinSpacing.s) {
                        Text(mediaSize + (stats.isEmpty ? "" : " · \(stats)")).foregroundStyle(.secondary)
                        Button("清除") {
                            Task {
                                await MediaCache.shared.clear()
                                await refresh()
                            }
                        }
                    }
                }
                Picker("预缓冲", selection: $forwardBuffer) {
                    Text("自动（系统决定）").tag(0.0)
                    Text("10 秒").tag(10.0)
                    Text("30 秒").tag(30.0)
                    Text("60 秒").tag(60.0)
                    Text("120 秒").tag(120.0)
                }
            } header: {
                Text("播放缓存（哔哩哔哩点播）")
            } footer: {
                Text("超限时按最近使用时间自动清理；直播与 YouTube 不缓存。").font(.caption).foregroundStyle(.secondary)
            }
            Section("图片缓存") {
                LabeledContent("封面与头像") {
                    HStack(spacing: TwinSpacing.s) {
                        Text(imageSize).foregroundStyle(.secondary)
                        Button("清除") {
                            Task {
                                await ImagePipeline.shared.clear()
                                await refresh()
                            }
                        }
                    }
                }
            }
            Section {
                FolderPickerRow(title: "保存位置", resolvedURL: DownloadSettings.folder, storedPath: $downloadFolder)
                Picker("清晰度", selection: $downloadQuality) {
                    Text("最高（账号能看的最高档）").tag(0)
                    Text("1080P").tag(80)
                    Text("720P").tag(64)
                    Text("480P").tag(32)
                }
                Picker("同时下载", selection: $concurrent) {
                    ForEach(1...4, id: \.self) { Text("\($0) 个").tag($0) }
                }
                LabeledContent("已下载") {
                    Text("\(downloads.items.filter { $0.state == .done }.count) 个 · "
                        + ByteCountFormatter.string(fromByteCount: downloads.completedBytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("下载（哔哩哔哩视频与番剧）")
            } footer: {
                Text("保存为 MP4（HEVC 优先，不转码），支持断点续传；直播和 YouTube 不支持下载，受版权保护或仅试看的番剧集无法下载。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("备用官方线路", selection: $mirror) {
                    ForEach(CDNPolicy.mirrors, id: \.self) {
                        Text($0.replacingOccurrences(of: ".bilivideo.com", with: "")).tag($0)
                    }
                }
            } header: {
                Text("线路")
            } footer: {
                Text("播放与下载只走 B 站官方 CDN，不使用 PCDN；主线路不可用时自动切换。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .onChange(of: mediaLimit) { MediaCache.shared.applyLimit() }
    }

    private func refresh() async {
        let media = await MediaCache.shared.usage()
        mediaSize = ByteCountFormatter.string(fromByteCount: media, countStyle: .file)
        let images = await ImagePipeline.shared.diskUsage()
        imageSize = ByteCountFormatter.string(fromByteCount: Int64(images), countStyle: .file)
        let s = MediaCache.shared.stats
        stats = s.hits + s.misses > 0 ? "本次命中 \(s.hits * 100 / (s.hits + s.misses))%" : ""
    }
}

// MARK: - 辅助控件

private struct MouseActionPicker: View {
    let trigger: PlayerPreferences.MouseTrigger
    @AppStorage private var action: String

    init(trigger: PlayerPreferences.MouseTrigger) {
        self.trigger = trigger
        _action = AppStorage(wrappedValue: trigger.defaultAction.rawValue, trigger.key)
    }

    var body: some View {
        Picker(trigger.title, selection: $action) {
            ForEach(PlayerPreferences.MouseAction.allCases.filter {
                trigger == .longPress ? ($0 == .none || $0 == .holdSpeed) : $0 != .holdSpeed
            }) { Text($0.title).tag($0.rawValue) }
        }
    }
}

/// 一行快捷键：显示当前组合键，“录制”后捕获下一次按键，“清除”取消快捷键，“恢复”回到默认。
private struct ShortcutRecorderRow: View {
    let command: ShortcutCommand
    @AppStorage private var stored: String
    @State private var recording = false
    @State private var monitor: Any?

    init(command: ShortcutCommand) {
        self.command = command
        _stored = AppStorage(wrappedValue: command.defaultShortcut.storage, command.key)
    }

    var body: some View {
        LabeledContent(command.title) {
            HStack(spacing: TwinSpacing.s) {
                Text(recording ? "请按下组合键…" : (StoredShortcut(storage: stored)?.display ?? "无"))
                    .font(.system(size: TwinFont.Size.small, weight: .medium, design: .rounded))
                    .foregroundStyle(recording ? Color.accentColor : .primary)
                    .frame(minWidth: 90, alignment: .trailing)
                Button(recording ? "取消" : "录制") { recording ? stop() : start() }
                Button("清除") { stored = "" }.disabled(stored.isEmpty)
                Button("恢复") { stored = command.defaultShortcut.storage }
                    .disabled(stored == command.defaultShortcut.storage)
            }
            .controlSize(.small)
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
                return nil
            }
            if let shortcut = StoredShortcut(event: event) {
                stored = shortcut.storage
                stop()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// 内容过滤（推荐、热门、搜索、YouTube 首页；不影响 UP 空间、关注动态、历史、收藏）。
private struct ContentFilterSection: View {
    let youtubeOn: Bool
    @AppStorage(FeedFilter.minDurationKey) private var minDuration = 0
    @AppStorage(FeedFilter.hideDramaKey) private var hideDrama = true
    @AppStorage(FeedFilter.hideShortsKey) private var hideShorts = true
    @AppStorage(FeedFilter.keywordsKey) private var keywords = ""
    @AppStorage(FeedFilter.blockedUpsKey) private var blockedUps = ""

    var body: some View {
        Section {
            Picker("隐藏短视频", selection: $minDuration) {
                Text("不隐藏").tag(0)
                Text("30 秒以下").tag(30)
                Text("1 分钟以下").tag(60)
                Text("3 分钟以下").tag(180)
            }
            Toggle(isOn: $hideDrama) {
                Text("隐藏短剧 / AI 短剧")
                Text("标题含短剧、漫剧、AI 剧或套路词搭配集数")
            }
            if youtubeOn {
                Toggle("隐藏 YouTube Shorts（60 秒以内）", isOn: $hideShorts)
            }
            RuleEditorRow(
                title: "屏蔽关键词",
                hint: "每行一个；用 / 包起来是正则，例如 /第\\d+集/",
                height: 64,
                text: $keywords)
            RuleEditorRow(
                title: "屏蔽的 UP 主 / 频道",
                hint: "每行一个名字；也可在卡片右键“不看「…」的视频”",
                height: 48,
                monospaced: false,
                text: $blockedUps)
        } header: {
            Text("内容过滤")
        } footer: {
            Text("作用于推荐、热门、搜索和 YouTube 首页；今天已过滤 \(FeedFilter.todayCount) 个。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 空降助手（B 站 Re:BilibiliSponsorBlock 社区节点 + 本地回退，YouTube SponsorBlock 社区数据）。
private struct SponsorBlockSection: View {
    @AppStorage(SponsorBlock.enabledKey) private var enabled = true

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Text("启用双平台空降助手")
                Text("B 站使用 Re:BilibiliSponsorBlock 社区空降节点（自动发现与切换，无数据时回退弹幕/评论本地识别）；YouTube 使用 SponsorBlock（均仅发送视频 ID 哈希前 4 位）")
            }
            if enabled {
                ForEach(SponsorBlock.Category.allCases) { CategoryRow(category: $0) }
            }
        } header: {
            Text("空降助手（B 站 & YouTube）")
        } footer: {
            Text("B 站自动从社区节点列表选择可用服务并故障切换，无需手动配置服务器；未命中或节点不可用时自动回退至弹幕与高赞评论本地识别。YouTube 使用 SponsorBlock（sponsor.ajay.app），跳过后控制条上均可“撤销”。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private struct CategoryRow: View {
        let category: SponsorBlock.Category
        @AppStorage private var mode: String

        init(category: SponsorBlock.Category) {
            self.category = category
            _mode = AppStorage(wrappedValue: category.defaultMode.rawValue, category.key)
        }

        var body: some View {
            Picker(selection: $mode) {
                ForEach(SponsorBlock.Mode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(Color(rgb: category.color)).frame(width: 8, height: 8)
                    Text(category.title)
                }
            }
        }
    }
}

/// 自定义字体（系统界面、弹幕、字幕）、本地字体导入与双语字幕样式预览。
private struct FontAndSubtitleSection: View {
    @AppStorage(FontSettings.systemFontKey) private var systemFont = ""
    @AppStorage(FontSettings.danmakuFontKey) private var danmakuFont = ""
    @AppStorage(FontSettings.danmakuStrokeWidthKey) private var danmakuStroke = 3.5
    @AppStorage(FontSettings.danmakuShadowKey) private var danmakuShadow = true
    @AppStorage(FontSettings.subtitleFontKey) private var subtitleFont = ""
    @AppStorage(FontSettings.subtitleFontSizeKey) private var subtitleSize = 18.0
    @AppStorage(FontSettings.subtitleBgOpacityKey) private var subtitleBgOpacity = 0.68

    @State private var families = FontSettings.availableFontFamilies()
    @State private var importedFonts = FontSettings.registerImportedFonts()
    @State private var importMessage: String?

    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("导入本地字体")
                    Text("支持 .ttf / .otf / .ttc，导入后立即出现在下方字体列表中")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("导入字体文件…") { importFont() }
            }
            if let importMessage {
                Text(importMessage).font(.caption).foregroundStyle(.secondary)
            }
            if !importedFonts.isEmpty {
                ForEach(importedFonts) { font in
                    HStack(spacing: TwinSpacing.s) {
                        Image(systemName: "textformat").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(font.familyName).font(TwinFont.body)
                            Text(font.id).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("设弹幕") { danmakuFont = font.familyName }.controlSize(.small)
                        Button("设字幕") { subtitleFont = font.familyName }.controlSize(.small)
                        Button("删除", role: .destructive) {
                            FontSettings.removeImportedFont(font)
                            if systemFont == font.familyName { systemFont = "" }
                            if danmakuFont == font.familyName { danmakuFont = "" }
                            if subtitleFont == font.familyName { subtitleFont = "" }
                            reloadFonts()
                        }
                        .controlSize(.small)
                    }
                }
            }
            Picker("系统界面字体", selection: $systemFont) {
                Text("跟随 macOS 系统默认").tag("")
                ForEach(families, id: \.self) { Text($0).tag($0) }
            }
            Picker("弹幕字体", selection: $danmakuFont) {
                Text("跟随系统默认").tag("")
                ForEach(families, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Text("弹幕描边粗细")
                Slider(value: $danmakuStroke, in: 1...6, step: 0.5)
                Text(String(format: "%.1fpx", danmakuStroke))
                    .font(TwinFont.meta).monospacedDigit().frame(width: 42, alignment: .trailing)
            }
            Toggle("弹幕柔和投影（Retina 显示增强）", isOn: $danmakuShadow)
            Picker("字幕字体", selection: $subtitleFont) {
                Text("跟随系统默认").tag("")
                ForEach(families, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Text("字幕字号")
                Slider(value: $subtitleSize, in: 13...32, step: 1)
                Text("\(Int(subtitleSize))pt")
                    .font(TwinFont.meta).monospacedDigit().frame(width: 42, alignment: .trailing)
            }
            HStack {
                Text("字幕底色不透明度")
                Slider(value: $subtitleBgOpacity, in: 0...0.95, step: 0.05)
                Text("\(Int((subtitleBgOpacity * 100).rounded()))%")
                    .font(TwinFont.meta).monospacedDigit().frame(width: 42, alignment: .trailing)
            }
            // 实时双语字幕预览
            VStack(spacing: 3) {
                Text("Welcome to TwinTV · 双语字幕预览")
                    .font(FontSettings.swiftUIFont(family: subtitleFont, size: subtitleSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
                Text("支持自定义字体、字号与高对比度阴影")
                    .font(FontSettings.swiftUIFont(family: subtitleFont, size: max(12, subtitleSize * 0.84), weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
            }
            .frame(maxWidth: .infinity)
            .padding(TwinSpacing.m)
            .background(
                Color.black.opacity(max(0.25, subtitleBgOpacity)),
                in: RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
        } header: {
            Text("字体与字幕外观")
        } footer: {
            Text("当前屏幕：\(FontSettings.displayCapabilitiesSummary())。自定义字体即时生效，弹幕与字幕互不干扰。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func importFont() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.font]
        guard panel.runModal() == .OK else { return }
        var importedNames: [String] = []
        for url in panel.urls {
            if let imported = try? FontSettings.importFontFile(from: url) {
                importedNames.append(imported.familyName)
            }
        }
        reloadFonts()
        if !importedNames.isEmpty {
            importMessage = "已导入：\(importedNames.joined(separator: "、"))"
        }
    }

    private func reloadFonts() {
        importedFonts = FontSettings.registerImportedFonts()
        families = FontSettings.availableFontFamilies()
    }
}
