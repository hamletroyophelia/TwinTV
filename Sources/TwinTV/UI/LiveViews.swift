import AVFoundation
import SwiftUI

/// 首页“直播”。第一项是「关注」（登录后默认停在这里），后面仍是推荐和分区。
struct LiveHomeView: View {
    enum Page: Hashable {
        case following
        case area(BiliAPI.LiveArea)

        var title: String {
            switch self {
            case .following: "关注"
            case .area(let area): area.title
            }
        }

        static let tabs: [Page] = [.following] + BiliAPI.LiveArea.allCases.map(Page.area)
    }

    let onSelect: (VideoCardItem) -> Void
    @State private var page: Page
    @State private var sort: BiliAPI.LiveSort = .online
    @State private var feed: FeedPresenter

    init(onSelect: @escaping (VideoCardItem) -> Void) {
        self.onSelect = onSelect
        let start: Page = AccountModel.shared.isLoggedIn ? .following : .area(.recommend)
        _page = State(initialValue: start)
        _feed = State(initialValue: .liveHome())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: TwinSpacing.sPlus) {
                ScrollView(.horizontal, showsIndicators: false) {
                    TwinTabBar(tabs: Page.tabs, selection: $page, title: \.title, compact: true)
                        .padding(.horizontal, TwinSpacing.xs)
                        .padding(.vertical, 2)
                }
                if case .area(let area) = page, area != .recommend {
                    TwinFilterMenu(
                        systemImage: "arrow.up.arrow.down", options: BiliAPI.LiveSort.allCases,
                        selection: $sort, title: \.title)
                }
            }
            .padding(.horizontal, TwinSpacing.page - 4)
            .padding(.bottom, 6)
            switch page {
            case .following:
                FollowedLivePage(onSelect: onSelect)
            case .area:
                VideoGridView(presenter: feed, onSelect: onSelect).id(ObjectIdentifier(feed))
            }
        }
        .onChange(of: page) {
            if case .area(let area) = page { feed = .live(area: area, sort: sort) }
        }
        .onChange(of: sort) {
            if case .area(let area) = page { feed = .live(area: area, sort: sort) }
        }
    }
}

/// 直播播放，对应 wiliwili `LiveActivity`：选 HLS 流交给 AVPlayer，经本机转发服务器补上 Referer。
///
/// 优化：
/// - 缓冲：起播停在直播点后 8 秒，卡一下就从这段缓冲里续上，不每次都往前跳；
/// - 只有落后超过大约 24 秒，或已经播起来后又卡住且直播点跑远了，才跳回一次；
/// - 线路回退：同一路流有多个 CDN 主机，起播失败时依次换下一个；
/// - 画质：按直播间提供的档位切换（原画、蓝光、超清……），重新取流；
/// - 直播弹幕：WebSocket 实时接收，叠在画面上滚动，侧栏同时列出最近的弹幕。
@MainActor
@Observable
final class LivePlayerModel {
    let roomID: Int
    let player = AVPlayer()
    private(set) var status = "加载中…"
    private(set) var qualities: [(qn: Int, name: String)] = []
    private(set) var currentQn = 0
    private(set) var messages: [LiveDanmakuMessage] = []
    weak var overlay: DanmakuOverlayView?

    typealias FetchRoom = @Sendable (Int, Int) async throws -> LivePlayInfo
    @ObservationIgnored private let fetchRoom: FetchRoom
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var endObservers: [NSObjectProtocol] = []
    private(set) var loading = false
    private var wantsPlay = true
    private var hasConnected = false
    private var server: LoopbackServer?
    private let danmaku = LiveDanmakuClient()
    private var itemObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var generation: UInt64 = 0
    /// 已经顺利出过画面。起播阶段的缓冲不算“卡住”。
    private var hasPlayed = false
    /// 进入缓冲的时刻。回到播放或暂停就清掉。
    private var waitingSince: Date?
    /// 上次为了追直播点而 seek 的时刻。避免刚跳完又跳。
    private var lastCatchUp: Date?
    private var catchingUp = false
    private var syncTask: Task<Void, Never>?
    /// 正在把一条弹幕发到直播间。
    private(set) var sendingDanmaku = false
    /// 发出去之后 WebSocket 会再推回同一句，用它避免画面上出现两条。
    private var echo = LiveDanmakuEcho()

    /// 侧栏保留的弹幕条数。
    private static let messageLimit = 200

    init(roomID: Int, fetch: @escaping FetchRoom = { try await BiliAPI.getRoomPlayInfo(roomID: $0, qn: $1) }) {
        self.fetchRoom = fetch
        self.roomID = roomID
        player.preventsDisplaySleepDuringVideoPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        player.defaultRate = 1
        danmaku.onMessage = { [weak self] msg in self?.receive(msg) }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self else { return }
                let state = self.player.timeControlStatus
                if self.player.currentItem?.status == .readyToPlay {
                    self.wantsPlay = state != .paused
                }
                PlaybackCenter.shared.setPlaying(state == .playing, owner: self)
            }
        }
    }

    func load(qn: Int = 10000, resume: Bool? = nil) {
        if let resume { wantsPlay = resume }
        else if player.currentItem != nil {
            wantsPlay = PlaybackControlsModel.shouldPause(status: player.timeControlStatus, rate: player.rate)
        }
        generation &+= 1
        let token = generation
        loadTask?.cancel()
        loading = true
        status = "加载中…"
        loadTask = Task { [weak self, roomID, fetchRoom] in
            do {
                let info = try await fetchRoom(roomID, qn)
                guard let self, token == self.generation, !Task.isCancelled else { return }
                guard info.liveStatus == 1 else {
                    self.endStream(self.hasConnected ? "直播已结束" : "主播还没有开播")
                    return
                }
                let candidates = info.hlsCandidates()
                guard let first = candidates.first else {
                    self.endStream("这个直播间目前没有可播放的官方 HLS 线路。")
                    return
                }
                self.currentQn = first.currentQn
                self.qualities = first.acceptQn.map { ($0, info.qnNames[$0] ?? "\($0)") }
                try await self.play(urls: candidates.flatMap(\.urls), index: 0, token: token)
            } catch {
                guard let self, token == self.generation, !Task.isCancelled else { return }
                // This generation has retired the old item's observers. Retire its sound and socket too.
                self.endStream(error.isCancellation ? "加载已取消" : error.twinUserMessage)
            }
        }
    }

    func retry() { load(qn: currentQn == 0 ? 10000 : currentQn, resume: true) }

    /// 用第 index 个 CDN 主机起播；item 失败时换下一个。
    private func play(urls: [URL], index: Int, token: UInt64) async throws {
        guard token == generation, !Task.isCancelled else { return }
        guard index < urls.count else {
            endStream("所有线路都无法播放，请稍后重试。")
            return
        }
        let url = urls[index]
        guard let host = url.host, let scheme = url.scheme, ["http", "https"].contains(scheme) else {
            try await play(urls: urls, index: index + 1, token: token)
            return
        }
        let server = LoopbackServer(
            playlists: [:], tracks: [:],
            upstreamHeaders: PlaybackSession.cdnHeaders(referer: "https://live.bilibili.com/\(roomID)"),
            origin: URL(string: "\(scheme)://\(host)"))
        let port = try await server.start()
        guard token == generation, !Task.isCancelled else {
            server.stop()
            return
        }
        guard var local = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            server.stop()
            throw URLError(.badURL)
        }
        local.scheme = "http"
        local.host = "127.0.0.1"
        local.port = Int(port)
        guard let address = local.url else { server.stop(); throw URLError(.badURL) }
        let item = AVPlayerItem(url: address)
        let previous = self.server
        self.server = server
        // 关掉“缓冲完就 seek 回原来的直播偏移”。那个行为就是卡一下、再往前跳一下。
        // 偏移只决定起播位置：停在直播点后面几秒，这段缓冲用来扛转发和抖动。
        item.automaticallyPreservesTimeOffsetFromLive = false
        item.configuredTimeOffsetFromLive = CMTime(seconds: LiveLatencyPolicy.offset, preferredTimescale: 600)
        item.preferredForwardBufferDuration = LiveLatencyPolicy.offset
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        itemObservation = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, token == self.generation, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.loading = false
                    self.status = ""
                    self.hasConnected = true
                case .failed:
                    self.loading = true
                    self.status = "正在更换直播线路…"
                    do { try await self.play(urls: urls, index: index + 1, token: token) }
                    catch {
                        guard self.generation == token else { return }
                        self.endStream("直播连接中断，请重试。")
                    }
                default: break
                }
            }
        }
        removeEndObservers()
        for (name, message) in [(AVPlayerItem.didPlayToEndTimeNotification, "直播已结束"),
                                (AVPlayerItem.failedToPlayToEndTimeNotification, "直播连接中断，请重试。")] {
            endObservers.append(NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token, self.player.currentItem === item else { return }
                    self.endStream(message)
                }
            })
        }
        player.defaultRate = 1
        player.replaceCurrentItem(with: item)
        previous?.stop()
        PlaybackCenter.shared.claim(owner: self, pause: { [weak self] in
            self?.wantsPlay = false
            self?.player.pause()
        }) { [weak self] in self?.close() }
        if wantsPlay { player.play() } else { player.pause() }
        if !hasConnected { danmaku.start(roomID: roomID) }
        startLiveSync()
    }

    /// 播放中每隔两秒看一次离直播点有多远。平时不动；落后很多才跳回偏移处。
    private func startLiveSync() {
        syncTask?.cancel()
        hasPlayed = false
        waitingSince = nil
        catchingUp = false
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                self.maintainLivePosition()
            }
        }
    }

    private func maintainLivePosition() {
        switch player.timeControlStatus {
        case .playing:
            if status == "直播缓冲时间较长，可重新连接。" { status = "" }
            hasPlayed = true
            waitingSince = nil
        case .waitingToPlayAtSpecifiedRate:
            if let waitingSince {
                if Date().timeIntervalSince(waitingSince) > 15 {
                    loading = false
                    status = "直播缓冲时间较长，可重新连接。"
                }
            } else { waitingSince = Date() }
        case .paused:
            waitingSince = nil
            return
        @unknown default:
            return
        }
        guard !catchingUp, let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue,
            range.duration.seconds > 1
        else { return }
        let end = CMTimeRangeGetEnd(range).seconds
        let now = player.currentTime().seconds
        guard end.isFinite, now.isFinite else { return }
        let waiting = waitingSince.map { Date().timeIntervalSince($0) } ?? 0
        guard LiveLatencyPolicy.action(latency: end - now, waiting: waiting, hasPlayed: hasPlayed) == .seek else { return }
        if let lastCatchUp, Date().timeIntervalSince(lastCatchUp) < 20 { return }
        seekNearLiveEdge(range)
    }

    /// 跳到直播点之前 `LiveLatencyPolicy.offset` 秒，留下缓冲。容差 1 秒，避免精确 seek 把刚攒下的缓冲清掉。
    private func seekNearLiveEdge(_ range: CMTimeRange) {
        let offset = CMTime(seconds: LiveLatencyPolicy.offset, preferredTimescale: 600)
        var target = CMTimeSubtract(range.end, offset)
        if CMTimeCompare(target, range.start) < 0 { target = range.start }
        let slop = CMTime(seconds: 1, preferredTimescale: 600)
        catchingUp = true
        lastCatchUp = Date()
        player.seek(to: target, toleranceBefore: slop, toleranceAfter: slop) { [weak self] _ in
            Task { @MainActor in self?.catchingUp = false }
        }
    }

    private func receive(_ msg: LiveDanmakuMessage) {
        // 屏蔽词对直播弹幕（画面与右侧聊天室）同样生效。自己刚发的那条回声不再画一次。
        if DanmakuFilter.cachedRules().blocks(msg.text) { return }
        if echo.consume(text: msg.text, user: msg.user, me: AccountModel.shared.user?.name ?? "") { return }
        show(msg)
    }

    /// 在当前直播间发一条普通滚动弹幕。成功返回 nil。只在用户点发送时调用，内容会发到登录账号上。
    func sendDanmaku(_ raw: String) async -> String? {
        if let reason = LiveDanmakuSend.rejection(for: raw) { return reason }
        guard AccountModel.shared.isLoggedIn else { return tr("wiliwili/home/common/no_login") }
        guard !sendingDanmaku else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        sendingDanmaku = true
        defer { sendingDanmaku = false }
        echo.note(text)
        do {
            try await BiliAPI.sendLiveDanmaku(roomID: roomID, text: text)
            let name = AccountModel.shared.user?.name ?? ""
            show(LiveDanmakuMessage(user: name.isEmpty ? "我" : name, text: text, color: 0xFFFFFF, guardLevel: 0))
            return nil
        } catch {
            echo.revoke(text)
            return error.twinUserMessage
        }
    }

    private func show(_ msg: LiveDanmakuMessage) {
        messages.append(msg)
        if messages.count > Self.messageLimit { messages.removeFirst(messages.count - Self.messageLimit) }
        let t = player.currentTime().seconds
        if t.isFinite { overlay?.append(DanmakuItem(live: msg.text, time: t + 0.05, color: msg.color)) }
    }

    /// 回到最新：跳到直播点前几秒，留出缓冲。没有可跳范围时重新取流。
    func goLive() {
        guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue, range.duration.seconds > 1 else {
            retry()
            return
        }
        seekNearLiveEdge(range)
        player.play()
    }

    private func removeEndObservers() {
        for observer in endObservers { NotificationCenter.default.removeObserver(observer) }
        endObservers.removeAll()
    }

    private func endStream(_ message: String) {
        close()
        status = message
    }

    func close() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        loading = false
        hasConnected = false
        removeEndObservers()
        syncTask?.cancel()
        syncTask = nil
        PlaybackCenter.shared.release(owner: self)
        danmaku.stop()
        itemObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        server?.stop()
        server = nil
    }
}

struct LivePlayerView: View {
    @State private var model: LivePlayerModel
    @AppStorage(DanmakuSettings.Key.on) private var danmakuOn = true
    @Environment(\.openSettings) private var openSettings
    let title: String
    let onClose: () -> Void

    init(roomID: Int, title: String, onClose: @escaping () -> Void) {
        _model = State(initialValue: LivePlayerModel(roomID: roomID))
        self.title = title
        self.onClose = onClose
    }

    var body: some View {
        PlayerPageScaffold(onClose: onClose, showsBackButton: false) {
            PlayerCard {
                PlayerView(
                    player: model.player, danmaku: [], danmakuVersion: 0,
                    danmakuOn: $danmakuOn,
                    title: title,
                    status: liveStatus,
                    onClose: onClose,
                    onOpenSettings: { openSettings() },
                    onOverlay: { model.overlay = $0 },
                    onGoLive: { model.goLive() },
                    liveQualityMenu: model.qualities.isEmpty ? nil : AnyView(liveQualityMenu))
                if !model.status.isEmpty {
                    VStack(spacing: TwinSpacing.m) {
                        if model.loading { ProgressView().controlSize(.large).tint(.white) }
                        Text(model.status).foregroundStyle(.white).multilineTextAlignment(.center)
                        if !model.loading {
                            HStack(spacing: TwinSpacing.m) {
                                Button("重新连接") { model.retry() }.buttonStyle(.borderedProminent)
                                if let room = URL(string: "https://live.bilibili.com/\(model.roomID)") {
                                    Link("在浏览器打开直播间", destination: room)
                                        .foregroundStyle(.white).underline()
                                }
                            }
                        }
                    }.padding(TwinSpacing.l)
                }
            }
            DanmakuComposer(
                danmakuOn: $danmakuOn, sending: model.sendingDanmaku, placeholder: "发个弹幕，马上出现在画面上"
            ) { await model.sendDanmaku($0) }
            PlayerTitle(text: title)
            LiveRoomDetails(roomID: model.roomID)
        } side: {
            LiveChatPanel(messages: model.messages)
        }
        .onAppear {
            PlayerContentInfo.isAnime = false
            model.load()
        }
        .onDisappear { model.close() }
    }

    /// 画质菜单：与点播清晰度菜单同样式（彩色徽标 + 名称）。
    private var liveQualityMenu: some View {
        Menu {
            Section("直播画质") {
                ForEach(model.qualities, id: \.qn) { q in
                    Button(q.qn == model.currentQn ? "✓ \(q.name)" : q.name) { model.load(qn: q.qn) }
                }
            }
        } label: {
            HStack(spacing: TwinSpacing.xs) {
                OpenIcon(name: liveQualityIcon(model.currentQn), size: 15, fallback: "crown.fill")
                Text(currentQualityName).font(.system(size: TwinFont.Size.meta, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(TwinTheme.bilibiliText)
            .padding(.horizontal, TwinSpacing.s)
            .frame(height: 24)
            .twinCapsule(.tinted(TwinTheme.bilibili))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换直播画质")
    }

    /// 直播画质档对应的开源图标（10000 原画、400 蓝光、250 超清、150 高清、80 流畅）。
    private func liveQualityIcon(_ qn: Int) -> String {
        switch qn {
        case 20000...: "material-symbols-4k"
        case 10000..<20000: "material-symbols-high-quality"
        case 250..<10000: "material-symbols-hd"
        default: "material-symbols-sd"
        }
    }

    private var currentQualityName: String {
        model.qualities.first { $0.qn == model.currentQn }?.name ?? "画质"
    }

    /// 直播画质档（10000 原画、400 蓝光、250 超清、150 高清、80 流畅）对应的外观。
    private func liveQualityStyle(_ qn: Int) -> QualityStyle {
        switch qn {
        case 30000...: QualityStyle(icon: "sparkles.tv.fill", color: QualityStyle.teal)
        case 20000..<30000: .quality(id: 120)
        case 10000..<20000: QualityStyle(icon: "crown.fill", color: QualityStyle.gold)
        case 400..<10000: .quality(id: 80)
        case 250..<400: .quality(id: 64)
        default: .quality(id: 32)
        }
    }

    private var liveStatus: String {
        let quality = model.qualities.first { $0.qn == model.currentQn }?.name ?? ""
        return [model.status, quality].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}


/// 直播页左栏：主播名片（头像、粉丝、关注、进入空间）、直播信息卡片（分区、人气、开播时间、房间号）、简介与标签。
/// 与视频页的简介区同一套卡片样式。
struct LiveRoomDetails: View {
    let roomID: Int
    @State private var info: LiveRoomInfo?
    @State private var anchor: SpaceProfile?
    @State private var following = false
    @Environment(\.openUpSpace) private var openUpSpace

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.mPlus) {
            if let info { metaRow(info) }
            if let anchor { anchorRow(anchor) }
            if let info {
                descriptionCard(info)
                statTiles(info)
                LiveRecommendations(roomID: roomID, info: info, anchorName: anchor?.name ?? "")
            }
        }
        .task(id: roomID) {
            guard let i = try? await BiliAPI.getLiveRoomInfo(roomID: roomID) else { return }
            info = i
            if let p = try? await BiliAPI.getSpaceProfile(mid: i.uid) {
                anchor = p
                following = p.following
            }
        }
    }

    private func anchorRow(_ p: SpaceProfile) -> some View {
        CreatorRow(
            avatar: BiliImage.url(p.face, BiliImage.faceExt), name: p.name,
            subtitle: "\(TwinFormat.num2w(p.fans)) 粉丝", badge: "直播",
            following: following,
            onOpen: { openUpSpace(p.mid) },
            onToggleFollow: { toggleFollow(p.mid) })
    }

    private func metaRow(_ i: LiveRoomInfo) -> some View {
        let area = i.areaName.isEmpty ? i.parentAreaName : i.areaName
        return PlayerMetaRow(items: [
            .init(icon: "lucide-flame", text: TwinFormat.num2w(i.online)),
            .init(icon: "lucide-layout-grid", text: area),
            .init(icon: "lucide-clock", text: liveSince(i.liveTime)),
            .init(icon: "lucide-hash", text: String(roomID)),
        ])
    }

    private func statTiles(_ i: LiveRoomInfo) -> some View {
        let areaTitle = i.parentAreaName.isEmpty ? "分区" : i.parentAreaName
        return PlayerStatGrid(items: [
            .init(icon: "lucide-flame", title: "人气", value: TwinFormat.num2w(i.online)),
            .init(icon: "lucide-heart", title: "关注", value: TwinFormat.num2w(i.attention)),
            .init(icon: "lucide-layout-grid", title: areaTitle, value: i.areaName.isEmpty ? "-" : i.areaName),
            .init(icon: "lucide-clock", title: "开播", value: liveSince(i.liveTime)),
            .init(icon: "lucide-hash", title: "房间号", value: String(roomID)),
        ])
    }

    private func descriptionCard(_ i: LiveRoomInfo) -> some View {
        let area = [i.parentAreaName, i.areaName].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            HStack(spacing: TwinSpacing.s) {
                Label("直播间简介", systemImage: "text.alignleft").font(TwinFont.sectionTitle)
                if !area.isEmpty {
                    Text(area)
                        .font(.system(size: TwinFont.Size.caption, weight: .medium))
                        .foregroundStyle(TwinTheme.bilibiliText)
                        .padding(.horizontal, TwinSpacing.s).frame(height: 20)
                        .twinCapsule(.tinted(TwinTheme.bilibili))
                }
                Spacer(minLength: 8)
            }
            if i.description.isEmpty {
                Text("主播没有写简介").font(TwinFont.body).foregroundStyle(.tertiary)
            } else {
                RichDescription(text: i.description)
            }
            if !i.tags.isEmpty {
                PlayerTagFlow(tags: i.tags)
            }
        }
        .playerInfoCard()
    }

    /// “2026-11-07 20:03:22” → “已播 2 小时 5 分”。
    private static let liveTimeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return f
    }()

    private func liveSince(_ text: String) -> String {
        guard let start = Self.liveTimeFormat.date(from: text) else { return "-" }
        let minutes = max(0, Int(Date().timeIntervalSince(start) / 60))
        return minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分" : "\(minutes) 分钟"
    }

    private func toggleFollow(_ mid: UInt64) {
        guard AccountModel.shared.isLoggedIn else { return }
        let target = !following
        following = target
        Task {
            do { try await BiliAPI.follow(mid: mid, target) } catch { following = !target }
        }
    }
}


/// 直播页左栏底部的推荐：同分区（同一个游戏 / 品类）的直播间、同一大类的直播间、主播的投稿视频。
struct LiveRecommendations: View {
    let roomID: Int
    let info: LiveRoomInfo
    let anchorName: String

    enum Tab: Hashable { case sameArea, sameParent, videos }

    @State private var tab: Tab = .sameArea
    @State private var sameArea: [VideoCardItem] = []
    @State private var sameParent: [VideoCardItem] = []
    @State private var videos: [VideoCardItem] = []
    @State private var loaded = false
    @Environment(\.openCard) private var openCard

    private var tabs: [(Tab, String, String)] {
        var t: [(Tab, String, String)] = []
        if !sameArea.isEmpty { t.append((.sameArea, "lucide-radio", info.areaName.isEmpty ? "同类直播" : "\(info.areaName) 直播")) }
        if !sameParent.isEmpty { t.append((.sameParent, "lucide-layout-grid", info.parentAreaName.isEmpty ? "更多直播" : "\(info.parentAreaName) 热门")) }
        if !videos.isEmpty { t.append((.videos, "lucide-play", anchorName.isEmpty ? "主播的视频" : "\(anchorName) 的视频")) }
        return t
    }

    private var items: [VideoCardItem] {
        switch tab {
        case .sameArea: sameArea
        case .sameParent: sameParent
        case .videos: videos
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            if !tabs.isEmpty {
                HStack(spacing: 6) {
                    ForEach(tabs, id: \.0) { key, icon, title in
                        Button {
                            withAnimation(TwinMotion.quick) { tab = key }
                        } label: {
                            HStack(spacing: 5) {
                                OpenIcon(name: icon, size: 13, fallback: "circle")
                                Text(title).lineLimit(1)
                            }
                            .font(.system(size: TwinFont.Size.small, weight: .medium))
                            .foregroundStyle(tab == key ? TwinTheme.bilibiliText : TwinTheme.textSoft)
                            .padding(.horizontal, TwinSpacing.m)
                            .frame(height: 28)
                            .twinCapsule(tab == key ? .tinted(TwinTheme.bilibili) : .neutral)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.twinPress)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: TwinSpacing.mPlus)], spacing: TwinSpacing.l) {
                    ForEach(items) { item in
                        Button { openCard(item) } label: { VideoCardView(item: item) }
                            .buttonStyle(.twinPress)
                    }
                }
                .id(tab)
                .transition(.opacity)
            } else if !loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 6)
        .task(id: roomID) { await load() }
    }

    private func load() async {
        async let area = try? BiliAPI.getAreaRooms(
            parentAreaID: info.parentAreaID, areaID: info.areaID, sort: .online, page: 1)
        async let parent = try? BiliAPI.getAreaRooms(
            parentAreaID: info.parentAreaID, areaID: 0, sort: .online, page: 1)
        async let archives = try? BiliAPI.getSpaceArchives(mid: info.uid, order: .pubdate, ps: 12)

        let areaRooms = (await area ?? []).filter { $0.roomID != roomID }.prefix(12)
        sameArea = areaRooms.enumerated().map { VideoCardItem(live: $0.element, index: $0.offset) }
        let shown = Set(areaRooms.map(\.roomID))
        let parentRooms = (await parent ?? []).filter { $0.roomID != roomID && !shown.contains($0.roomID) }.prefix(12)
        sameParent = parentRooms.enumerated().map { VideoCardItem(live: $0.element, index: 100 + $0.offset) }
        videos = (await archives?.items ?? []).prefix(12).enumerated().map { VideoCardItem(space: $0.element, index: 200 + $0.offset) }
        loaded = true
        if sameArea.isEmpty { tab = sameParent.isEmpty ? .videos : .sameParent }
    }
}
