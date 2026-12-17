import SwiftUI

/// 首页右上角的“推荐调节”按钮：点开是调节面板。不是官方推荐时按钮带平台色，一眼能看出推荐被调过。
struct RecommendTunerButton: View {
    let platform: RecPlatform
    @AppStorage private var mode: String
    @State private var open = false

    init(platform: RecPlatform) {
        self.platform = platform
        _mode = AppStorage(wrappedValue: RecMode.official.rawValue, RecConfig.key("mode", platform))
    }

    private var accent: Color { platform == .bilibili ? TwinTheme.bilibili : TwinTheme.youtube }
    private var current: RecMode { RecMode(rawValue: mode) ?? .official }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: current == .official ? "slider.horizontal.3" : current.icon)
                    .font(.system(size: TwinFont.Size.body, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                if current != .official {
                    Text(current.title).font(TwinFont.subTab).transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .foregroundStyle(current == .official ? TwinTheme.textSoft : TwinTheme.text(for: accent))
            .padding(.horizontal, current == .official ? 0 : 12)
            .frame(minWidth: 36)
            .frame(height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.twinPress)
        .twinGlass(in: Capsule(), interactive: true)
        .animation(TwinMotion.quick, value: current)
        .help("推荐调节：\(current.title)")
        .popover(isPresented: $open, arrowEdge: .top) {
            RecommendTunerPanel(platform: platform)
        }
    }
}

/// 推荐调节面板：推荐方式、预设 / 时期、强度、兴趣画像。改动立即生效（首页会重新加载）。
struct RecommendTunerPanel: View {
    let platform: RecPlatform
    @AppStorage private var modeRaw: String
    @AppStorage private var preset: String
    @AppStorage private var period: String
    @AppStorage private var strength: Int
    @AppStorage(InterestStore.collectKey) private var collect = true
    @AppStorage(RecTuning.smartRankKey) private var smartRank = true
    @AppStorage(RecTuning.antiClickbaitKey) private var antiClickbait = true
    @AppStorage(RecTuning.durationPrefKey) private var durationPrefRaw = RecDurationPreference.any.rawValue
    @AppStorage(RecTuning.watchTimeWeightKey) private var watchTimeWeight = 1.0
    @AppStorage(RecTuning.watchCountWeightKey) private var watchCountWeight = 1.0
    @State private var current = InterestProfile()
    @State private var periods: [InterestPeriod] = []
    @State private var periodProfile = InterestProfile()
    @State private var watchStats = WatchStats()
    @State private var feedbackCount = 0
    @State private var boostedCreators: [String] = []
    @State private var confirmClear = false

    init(platform: RecPlatform) {
        self.platform = platform
        _modeRaw = AppStorage(wrappedValue: RecMode.official.rawValue, RecConfig.key("mode", platform))
        _preset = AppStorage(wrappedValue: RecPreset.all[0].name, RecConfig.key("preset", platform))
        _period = AppStorage(wrappedValue: "", RecConfig.key("period", platform))
        _strength = AppStorage(wrappedValue: 60, RecConfig.key("strength", platform))
    }

    private var accent: Color { platform == .bilibili ? TwinTheme.bilibili : TwinTheme.youtube }
    private var mode: RecMode { RecMode(rawValue: modeRaw) ?? .official }
    private var selectedPeriod: String { period.isEmpty ? (periods.last?.key ?? "") : period }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TwinSpacing.mPlus) {
                HStack(alignment: .firstTextBaseline) {
                    Text("推荐调节").font(.system(size: TwinFont.Size.large, weight: .semibold))
                    Text(platform.name).font(TwinFont.meta).foregroundStyle(.secondary)
                }

                PanelSection(title: "推荐方式") {
                    ForEach(Array(RecMode.allCases.enumerated()), id: \.element) { index, item in
                        if index > 0 { Divider().padding(.leading, 40) }
                        modeRow(item)
                    }
                }

                if mode == .preset { presetGrid.transition(.opacity) }
                if mode == .period { periodList.transition(.opacity) }

                if mode != .official {
                    PanelSection(title: "强度") {
                        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                            HStack {
                                Slider(value: strengthBinding, in: 10...100, step: 10).tint(accent)
                                Text("\(strength)%").font(TwinFont.stat).frame(width: 40, alignment: .trailing)
                            }
                            Text(strength >= 100 ? "只显示所选方式的内容，不混入官方推荐" : "每页约 \(strength)% 来自所选方式，其余是官方推荐")
                                .font(.system(size: TwinFont.Size.caption)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, TwinSpacing.sPlus).padding(.vertical, TwinSpacing.s)
                    }
                    .transition(.opacity)
                }

                algorithmSection

                profileSection

                PanelSection(title: "数据") {
                    PanelToggleRow(title: "记录观看兴趣", caption: "只存在这台 Mac 上，用来生成画像；不上传", isOn: $collect)
                    Divider().padding(.leading, TwinSpacing.sPlus)
                    HStack {
                        Text("已记录 \(watchStats.totalWatchCount) 次观看 · 累计 \(watchStats.watchTimeText)").font(TwinFont.body)
                        Spacer()
                        Button("清除…", role: .destructive) { confirmClear = true }
                            .controlSize(.small)
                            .disabled(current.isEmpty && periods.isEmpty)
                    }
                    .padding(.horizontal, TwinSpacing.sPlus).padding(.vertical, 7)
                }
            }
            .padding(TwinSpacing.l)
            .animation(TwinMotion.quick, value: mode)
        }
        .frame(width: 360)
        .frame(maxHeight: 640)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: InterestStore.didChange).receive(on: RunLoop.main)) { _ in reload() }
        .onChange(of: period) { reload() }
        .confirmationDialog("清除\(platform.name)的兴趣画像？", isPresented: $confirmClear) {
            Button("清除画像数据", role: .destructive) {
                InterestStore.shared.clear(platform)
                if mode == .profile || mode == .period { modeRaw = RecMode.official.rawValue }
            }
        } message: {
            Text("只删除这台 Mac 上记录的观看兴趣，不影响\(platform.name)账号里的历史记录。")
        }
    }

    private var strengthBinding: Binding<Double> {
        Binding(get: { Double(strength) }, set: { strength = Int($0) })
    }

    private func reload() {
        let store = InterestStore.shared
        current = store.currentProfile(platform)
        periods = store.periods(platform)
        periodProfile = store.profile(platform, period: selectedPeriod)
        watchStats = store.watchStats(platform)
        feedbackCount = RecFeedback.shared.count(platform)
        boostedCreators = CreatorPreferenceStore.shared.boostedAuthors(platform)
    }

    private var algorithmSection: some View {
        let selectedDuration = RecDurationPreference(rawValue: durationPrefRaw) ?? .any
        return PanelSection(title: "算法优化") {
            PanelToggleRow(
                title: "智能重排",
                caption: "融合关键词、点赞、投币、收藏、常看博主与新鲜度，本地重排推荐顺序",
                isOn: $smartRank)
            Divider().padding(.leading, TwinSpacing.sPlus)
            PanelToggleRow(
                title: "降权标题党与营销号",
                caption: "自动识别夸张标题与超短引流视频并压低排序",
                isOn: $antiClickbait)
                .disabled(!smartRank)
                .opacity(smartRank ? 1 : 0.5)
            Divider().padding(.leading, TwinSpacing.sPlus)
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                HStack {
                    Text("时长偏好").font(TwinFont.body)
                    Spacer()
                    Text(selectedDuration.caption)
                        .font(.system(size: TwinFont.Size.caption))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    ForEach(RecDurationPreference.allCases) { pref in
                        TwinChip(
                            title: pref.title,
                            selected: pref == selectedDuration,
                            accent: accent
                        ) {
                            durationPrefRaw = pref.rawValue
                        }
                    }
                }
            }
            .padding(.horizontal, TwinSpacing.sPlus)
            .padding(.vertical, TwinSpacing.s)
            .disabled(!smartRank)
            .opacity(smartRank ? 1 : 0.5)
            Divider().padding(.leading, TwinSpacing.sPlus)
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                HStack {
                    Text("观看时长权重").font(TwinFont.body)
                    Spacer()
                    Text("\(Int((watchTimeWeight * 100).rounded()))%")
                        .font(TwinFont.stat)
                        .foregroundStyle(.secondary)
                }
                Slider(value: $watchTimeWeight, in: 0...2, step: 0.25).tint(accent)
                Text("越高越偏向累计观看时长更久的博主与内容时长")
                    .font(.system(size: TwinFont.Size.caption))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, TwinSpacing.sPlus)
            .padding(.vertical, TwinSpacing.s)
            .disabled(!smartRank)
            .opacity(smartRank ? 1 : 0.5)
            Divider().padding(.leading, TwinSpacing.sPlus)
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                HStack {
                    Text("观看次数权重").font(TwinFont.body)
                    Spacer()
                    Text("\(Int((watchCountWeight * 100).rounded()))%")
                        .font(TwinFont.stat)
                        .foregroundStyle(.secondary)
                }
                Slider(value: $watchCountWeight, in: 0...2, step: 0.25).tint(accent)
                Text("越高越偏向反复观看、高频打开的博主与话题")
                    .font(.system(size: TwinFont.Size.caption))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, TwinSpacing.sPlus)
            .padding(.vertical, TwinSpacing.s)
            .disabled(!smartRank)
            .opacity(smartRank ? 1 : 0.5)
            if !boostedCreators.isEmpty {
                Divider().padding(.leading, TwinSpacing.sPlus)
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    HStack {
                        Text("优先推荐的\(platform.authorNoun)（\(boostedCreators.count)）")
                            .font(TwinFont.small)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("清空") {
                            CreatorPreferenceStore.shared.clear(platform)
                            reload()
                        }
                        .controlSize(.small)
                    }
                    FlowLayout(spacing: 6) {
                        ForEach(boostedCreators, id: \.self) { creator in
                            TwinChip(
                                title: creator,
                                systemImage: "star.fill",
                                selected: true,
                                accent: accent
                            ) {
                                CreatorPreferenceStore.shared.toggleBoost(creator, platform: platform)
                                reload()
                            }
                        }
                    }
                }
                .padding(.horizontal, TwinSpacing.sPlus)
                .padding(.vertical, TwinSpacing.s)
            }
            if feedbackCount > 0 {
                Divider().padding(.leading, TwinSpacing.sPlus)
                HStack {
                    Text("已学习 \(feedbackCount) 条“不感兴趣”负反馈")
                        .font(TwinFont.small)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重置") {
                        RecFeedback.shared.clear(platform)
                        reload()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, TwinSpacing.sPlus)
                .padding(.vertical, 7)
            }
        }
    }

    /// 需要画像的方式在画像为空时不能选。
    private func unavailableReason(_ item: RecMode) -> String? {
        switch item {
        case .profile where current.isEmpty: "还没有观看记录"
        case .creators where current.creatorAffinities.isEmpty && boostedCreators.isEmpty: "还没有观看或星标的\(platform.authorNoun)"
        case .period where periods.isEmpty: "还没有观看记录"
        default: nil
        }
    }

    private func modeRow(_ item: RecMode) -> some View {
        let selected = item == mode
        let unavailable = unavailableReason(item)
        return Button {
            modeRaw = item.rawValue
        } label: {
            HStack(spacing: TwinSpacing.sPlus) {
                Image(systemName: item.icon)
                    .font(TwinFont.subTab)
                    .foregroundStyle(selected ? TwinTheme.text(for: accent) : .secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: TwinFont.Size.body, weight: selected ? .semibold : .regular))
                    Text(unavailable ?? item.caption).font(.system(size: TwinFont.Size.caption)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: TwinFont.Size.caption, weight: .bold)).foregroundStyle(TwinTheme.text(for: accent))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, TwinSpacing.sPlus).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable != nil)
        .opacity(unavailable == nil ? 1 : 0.5)
    }

    private var presetGrid: some View {
        PanelSection(title: "频道") {
            FlowLayout(spacing: 6) {
                ForEach(RecPreset.all) { item in
                    TwinChip(title: item.name, systemImage: item.icon, selected: item.name == preset, accent: accent) {
                        preset = item.name
                    }
                }
            }
            .padding(TwinSpacing.sPlus)
        }
    }

    private var periodList: some View {
        PanelSection(title: "时期") {
            ForEach(Array(periods.enumerated()), id: \.element) { index, item in
                if index > 0 { Divider().padding(.leading, TwinSpacing.sPlus) }
                Button {
                    period = item.key
                } label: {
                    HStack {
                        Text(item.title).font(.system(size: TwinFont.Size.body, weight: item.key == selectedPeriod ? .semibold : .regular))
                        Spacer()
                        Text("\(item.count) 次观看").font(TwinFont.meta).foregroundStyle(.secondary)
                        Image(systemName: "checkmark").font(.system(size: TwinFont.Size.caption, weight: .bold)).foregroundStyle(TwinTheme.text(for: accent))
                            .opacity(item.key == selectedPeriod ? 1 : 0)
                    }
                    .padding(.horizontal, TwinSpacing.sPlus).padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 兴趣画像：时光机时显示所选月份的，其余显示当前的。
    private var profileSection: some View {
        let shown = mode == .period ? periodProfile : current
        let title = mode == .period ? "那时的画像" : "兴趣画像（最近 30 天）"
        return PanelSection(title: title) {
            if shown.isEmpty {
                Text("在这里看几个视频后，会按分区和\(platform.authorNoun)生成画像。")
                    .font(TwinFont.small).foregroundStyle(.secondary)
                    .padding(TwinSpacing.sPlus)
            } else {
                VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
                    if mode != .period, watchStats.last30DaysCount > 0 {
                        HStack(spacing: TwinSpacing.s) {
                            statPill(label: "近 7 天", value: "\(watchStats.last7DaysCount) 次")
                            statPill(label: "平均完播", value: watchStats.completionText)
                            statPill(label: "活跃时段", value: watchStats.peakPeriodLabel)
                        }
                    }
                    if !shown.categories.isEmpty { bars("分区", Array(shown.categories.prefix(5))) }
                    if !shown.creatorAffinities.isEmpty {
                        creatorBars(platform.authorNoun, Array(shown.creatorAffinities.prefix(6)))
                    } else if !shown.authors.isEmpty {
                        bars(platform.authorNoun, Array(shown.authors.prefix(5)))
                    }
                    if !shown.tags.isEmpty {
                        Text(shown.tags.prefix(10).map(\.name).joined(separator: " · "))
                            .font(.system(size: TwinFont.Size.caption)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(TwinSpacing.sPlus)
            }
        }
    }

    private func statPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: TwinFont.Size.micro, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: TwinFont.Size.small, weight: .semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, TwinSpacing.s)
        .padding(.vertical, 6)
        .twinSurface(radius: TwinRadius.cover, border: false)
    }

    private func creatorBars(_ title: String, _ entries: [InterestProfile.CreatorAffinity]) -> some View {
        let top = max(0.01, entries.first?.score ?? 1.0)
        return VStack(alignment: .leading, spacing: TwinSpacing.xs) {
            HStack {
                Text(title).font(.system(size: TwinFont.Size.caption, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Text("点星标优先推荐").font(.system(size: TwinFont.Size.micro)).foregroundStyle(.tertiary)
            }
            ForEach(entries) { entry in
                let starred = boostedCreators.contains(entry.name)
                HStack(spacing: 6) {
                    Button {
                        CreatorPreferenceStore.shared.toggleBoost(entry.name, platform: platform)
                        reload()
                    } label: {
                        Image(systemName: starred ? "star.fill" : "star")
                            .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                            .foregroundStyle(starred ? TwinTheme.text(for: accent) : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(starred ? "取消优先推荐「\(entry.name)」" : "优先推荐「\(entry.name)」")

                    Text(entry.name).font(TwinFont.small).lineLimit(1).frame(width: 96, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(accent.opacity(starred ? 0.95 : 0.72))
                            .frame(width: max(4, geo.size.width * CGFloat(entry.score / top)))
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 6)
                    Text(entry.completionPercent.map { "\($0)%" } ?? "\(entry.watchCount)次")
                        .font(TwinFont.stat)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }
        }
    }

    private func bars(_ title: String, _ entries: [InterestProfile.Entry]) -> some View {
        let top = max(1, entries.first?.count ?? 1)
        return VStack(alignment: .leading, spacing: TwinSpacing.xs) {
            Text(title).font(.system(size: TwinFont.Size.caption, weight: .medium)).foregroundStyle(.secondary)
            ForEach(entries) { entry in
                HStack(spacing: TwinSpacing.s) {
                    Text(entry.name).font(TwinFont.small).lineLimit(1).frame(width: 110, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(accent.opacity(0.75))
                            .frame(width: max(4, geo.size.width * CGFloat(entry.count) / CGFloat(top)))
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 6)
                    Text("\(entry.count)").font(TwinFont.stat).foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
                }
            }
        }
    }
}
