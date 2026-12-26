import VideoToolbox
import AVFoundation
import AppKit
import Foundation
import Observation

/// 播放器状态：持有 AVPlayer 与当前的 `PlaybackSession`，对外发布播放进度与错误。
///
/// 对应 wiliwili 的 `MPVCore`（播放控制）与 `VideoDetail` presenter 中取流、起播的部分。
/// 每次 `load` 让 `generation` 加一，旧的异步结果按代次丢弃，避免快速切换视频时串台。
@MainActor
@Observable
final class PlayerModel {
    enum Status: Equatable {
        case idle
        case loading
        case playing
        case failed(String)
    }

    let player = AVPlayer()
    private(set) var status: Status = .idle
    /// 没有界面直接读它（控制条读的是 PlaybackControlsModel.currentTime），不进观察，省掉每秒 4 次的通知。
    @ObservationIgnored private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var qualityName = ""
    /// 正在播放的清晰度编号（自动时为自动选中的最高档）。
    private(set) var playingQuality = 0 {
        didSet { PlayerHDRState.shared.active = playingIsHDR }
    }
    private(set) var codecName = ""

    /// 清晰度菜单的一项。
    struct QualityOption: Identifiable, Hashable, Sendable {
        let id: Int
        let name: String
        var isHDR: Bool { PlaybackSession.hdrQualityIDs.contains(id) }
        /// 菜单按钮上的简短名称（“1080P 高清” → “1080P”）。
        var shortName: String { Self.short(name) }

        /// “高清 1080P+” → “1080P+”，“超清 4K” → “4K”；没有数字的（“杜比视界”）原样。
        static func short(_ name: String) -> String {
            let parts = name.split(separator: " ").map(String.init)
            return parts.first { $0.rangeOfCharacter(from: .decimalDigits) != nil } ?? parts.first ?? name
        }
    }

    /// 本稿件实际提供的清晰度（从高到低）；未登录或非大会员时高画质不会出现在这里。
    private(set) var qualityOptions: [QualityOption] = []
    /// 本稿件是否提供 Hi-Res 无损 / 杜比全景声音轨；没有就不在菜单里显示。
    private(set) var hasHiRes = false
    private(set) var hasDolbyAudio = false
    /// 当前选择：清晰度 nil 为自动。
    private(set) var streamOptions = PlaybackSession.StreamOptions()
    /// 实际在播的音质（选了但稿件没有时回到标准）。
    var activeAudio: PlaybackSession.AudioChoice {
        switch streamOptions.audio {
        case .hiRes where hasHiRes: .hiRes
        case .dolby where hasDolbyAudio: .dolby
        default: .standard
        }
    }

    /// 记住的偏好：清晰度 ID（0 为自动）与音质。
    static let preferredQualityKey = "player.preferredQuality"
    static let preferredAudioKey = "player.preferredAudio"
    @ObservationIgnored private var lastPlayURL: PlayURL?
    @ObservationIgnored private var lastReferer = ""
    @ObservationIgnored private var lastSubtitles: [SubtitleTrack] = []
    /// 本次是从上次观看位置续播的（秒）；播放页据此提示“已从 xx 继续播放”。
    private(set) var resumedFrom: Double?
    /// 片头片尾（番剧等）；“跳过片头片尾”打开时，播到这里自动跳过一次。
    private(set) var clipRanges: [ClipInfo] = []
    /// 进度条附加信息（分段、高能进度条、预览缩略图、片段标记）。
    private(set) var seekExtras = SeekBarExtras()
    @ObservationIgnored private var skippedClips = Set<Int>()
    /// 空降助手状态机与远程/本地回退协调状态。
    @ObservationIgnored private var sponsorState = BiliSponsorSessionState()
    /// 刚自动跳过的片段（显示“已跳过 · 撤销”提示）。
    private(set) var skipNotice: (title: String, undoTo: Double)?
    @ObservationIgnored private var skipNoticeTask: Task<Void, Never>?
    /// 当前位于“显示跳过按钮”的片段里：控制条上方显示“跳过”。
    private(set) var manualSkip: SponsorBlock.Segment?
    /// 社区标注的高能空降点（在到达之前可一键空降）。
    private(set) var sponsorHighlight: SponsorBlock.Highlight?
    /// 当前分 P 的弹幕；`danmakuVersion` 每次替换时加一，播放器视图据此把新数据交给弹幕层。
    private(set) var danmaku: [DanmakuItem] = []
    private(set) var danmakuVersion = 0
    /// 供本地空降识别使用的热门/置顶评论快照（由 `VideoDetailModel` 传入）。
    @ObservationIgnored private var airdropComments: [Comment] = []
    /// 当前分 P 的 CC / 双语字幕轨（供音乐模式与同步歌词使用）。
    private(set) var subtitleTracks: [SubtitleTrack] = []

    /// 观看进度上报（进度秒, 时长秒）。由播放页设置；播放中每 15 秒一次，停止时再报一次。
    var progressReporter: (@Sendable (Int, Int) async -> Void)?
    /// 观看完成度（0–1）的回调，由播放页设置，用于本机的兴趣画像。
    var watchTracker: (@Sendable (Double) -> Void)?
    /// 控制中心里显示的标题与作者，由播放页设置。
    var nowPlayingTitle = ""
    /// 封面（仅音频播放时铺在画面区域）。
    var coverURL: URL?
    var audioOnly: Bool { streamOptions.audioOnly }
    private(set) var supportsAudioOnly = false
    private(set) var switchError: String?

    /// 仅音频：只取音频流，不下载画面；从当前位置继续。
    func setAudioOnly(_ on: Bool) {
        guard supportsAudioOnly, streamOptions.audioOnly != on else { return }
        streamOptions.audioOnly = on
        PlaybackCenter.shared.setPlaying(player.timeControlStatus == .playing && !on, owner: self)
        restartStream()
    }
    var nowPlayingArtist = ""
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    /// 当前分 P 播放到结尾时调用（每个 item 一次），由播放页按“播放方式”决定下一步。
    var onEnded: (@MainActor () -> Void)?
    @ObservationIgnored var onNext: (@MainActor () -> Void)?
    @ObservationIgnored private var switchTask: Task<Void, Never>?
    @ObservationIgnored private var streamVersion: UInt64 = 0
    @ObservationIgnored private var appliedOptions = PlaybackSession.StreamOptions()
    private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var lastReportWallTime: CFTimeInterval = -.infinity
    /// 上报间隔：与网页端心跳同量级，足够让“历史记录”续播准确，又不频繁请求。
    private static let reportInterval: TimeInterval = 15

    private var session: PlaybackSession?
    private var generation: UInt64 = 0
    private var timeObserver: Any?
    private var itemObservation: NSKeyValueObservation?
    /// 当前视频关联的在途异步任务（取流、弹幕、高能进度条、雪碧图、空降助手）：切视频或关闭时统一取消，避免挤占连接池。
    @ObservationIgnored private var activeTasks: [Task<Void, Never>] = []

    var activeTaskCount: Int { activeTasks.count }

    @discardableResult
    func trackTask(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let task = Task { @MainActor in await operation() }
        activeTasks.append(task)
        return task
    }

    private func cancelActiveTasks() {
        for task in activeTasks { task.cancel() }
        activeTasks.removeAll()
    }

    private func publishNowPlaying() {
        guard player.currentItem != nil, PlaybackCenter.shared.isOwner(self) else { return }
        NowPlaying.update(player: player, title: nowPlayingTitle, artist: nowPlayingArtist, duration: duration, next: onNext)
    }

    private let downloadStore: DownloadManager?
    var downloads: DownloadManager { downloadStore ?? .shared }

    init(downloads: DownloadManager? = nil) {
        self.downloadStore = downloads
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        // 播放/暂停变化时更新控制中心（其余时间系统按速率自行推算进度）。
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.publishNowPlaying() }
        }
        // 同步防息屏断言：仅在有画面的实际播放期间阻止息屏（仅音频模式下允许屏幕正常熄灭）。
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self else { return }
                let playing = self.player.timeControlStatus == .playing
                PlaybackCenter.shared.setPlaying(playing && !self.audioOnly, owner: self)
                if !playing, self.player.timeControlStatus == .paused { self.recordLocalProgress() }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.player.currentItem != nil, time.seconds.isFinite else { return }
                let sec = max(0, time.seconds)
                if abs(sec - self.currentTime) >= 0.05 {
                    self.currentTime = sec
                }
                self.skipClipIfNeeded()
                self.skipSponsorIfNeeded()
                if self.player.timeControlStatus == .playing,
                    CACurrentMediaTime() - self.lastReportWallTime > Self.reportInterval
                {
                    self.reportProgress()
                }
            }
        }
    }

    /// 一次播放请求：怎样取播放地址，以及 CDN 需要的 Referer（视频页或番剧页地址）。
    struct Request: Sendable {
        let cid: UInt64
        let referer: String
        /// 用于取 CC 字幕（番剧的每集也有 bvid）。
        var bvid = ""
        var series = false
        let fetch: @Sendable () async throws -> PlayURL

        static func video(bvid: String, cid: UInt64) -> Request {
            Request(cid: cid, referer: "https://www.bilibili.com/video/\(bvid)", bvid: bvid) {
                try await BiliAPI.getVideoURL(bvid: bvid, cid: cid)
            }
        }

        static func episode(epID: UInt64, cid: UInt64, bvid: String = "") -> Request {
            Request(cid: cid, referer: "https://www.bilibili.com/bangumi/play/ep\(epID)", bvid: bvid, series: true) {
                try await BiliAPI.getSeasonURL(cid: cid)
            }
        }
    }

    private(set) var lastRequest: Request?
    @ObservationIgnored private var progressStore: PlaybackProgress?
    @ObservationIgnored private var playbackAccount = -1
    @ObservationIgnored private var finished = false

    private func recordLocalProgress() {
        guard let request = lastRequest, let progressStore,
              UserDefaults.standard.bool(forKey: AppSettings.Key.resumePlayback) else { return }
        progressStore.save(String(request.cid), time: currentTime, duration: duration, finished: finished)
    }

    /// 加载并播放一个分 P。`startTime` 为续播位置（秒）。
    func load(bvid: String, cid: UInt64, startTime: Double? = nil) {
        load(.video(bvid: bvid, cid: cid), startTime: startTime)
    }

    func load(_ request: Request, startTime: Double? = nil, localOnly: Bool = false) {
        stop()
        lastRequest = request
        let cid = request.cid
        finished = false
        playbackAccount = AccountModel.shared.sessionVersion
        progressStore = PlaybackProgress(scope: AccountModel.shared.scope)
        let resumeEnabled = UserDefaults.standard.bool(forKey: AppSettings.Key.resumePlayback)
        resumedFrom = nil
        clipRanges = []
        seekExtras = SeekBarExtras()
        skippedClips = []
        sponsorState.reset()
        manualSkip = nil
        sponsorHighlight = nil
        skipNotice = nil
        let token = generation
        status = .loading
        danmaku = []
        danmakuVersion += 1
        airdropComments = []
        subtitleTracks = []
        if localOnly {
            // 从下载页进入时直接打开本机分片，不尝试网络取流、弹幕或上报。
            progressReporter = nil
            watchTracker = nil
            guard let local = downloads.localFile(cid: cid) else {
                status = .failed("下载文件已移动或损坏，请返回下载页重新下载。")
                return
            }
            let initial = progressStore?.start(String(cid), explicit: startTime, enabled: resumeEnabled)
            if startTime == nil { resumedFrom = initial }
            startLocal(local.url, qualityName: local.item.qualityName, startTime: initial, token: token)
            return
        }
        // 弹幕、空降助手与取流并行；失败不影响播放。
        loadSponsorSegments(bvid: request.bvid, cid: cid, token: token)
        trackTask { [weak self] in
            guard let items = try? await BiliAPI.getDanmaku(cid: cid), let self, token == self.generation, !Task.isCancelled else { return }
            self.danmaku = items
            self.danmakuVersion += 1
            self.refreshDanmakuHeatmap()
            self.refreshLocalAirdrop()
        }
        // 已下载的视频：直接播本地文件，不取流（弹幕、高能进度条、空降助手仍在线取，失败不影响播放）。
        if let local = downloads.localFile(cid: cid) {
            loadSeekExtras(bvid: request.bvid, cid: cid, token: token)
            let initial = progressStore?.start(String(cid), explicit: startTime, enabled: resumeEnabled)
            if startTime == nil { resumedFrom = initial }
            startLocal(local.url, qualityName: local.item.qualityName, startTime: initial, token: token)
            return
        }
        trackTask { [weak self] in
            guard let self else { return }
            do {
                // 取流与字幕并行；字幕失败不影响播放。
                async let info = BiliAPI.getPlayerInfo(bvid: request.bvid, cid: cid)
                let playURL = try await request.fetch()
                let playerInfo = await info
                guard token == self.generation, !Task.isCancelled else { return }
                let subtitles = playerInfo.subtitles
                let initial = self.progressStore?.start(
                    String(cid), explicit: startTime,
                    remote: self.playbackAccount == AccountModel.shared.sessionVersion ? playerInfo.lastPlayTime : nil,
                    duration: Double(playURL.timelength) / 1000, enabled: resumeEnabled)
                if startTime == nil { self.resumedFrom = initial }
                self.clipRanges = playURL.clipInfoList
                self.seekExtras.chapters = playerInfo.chapters
                self.loadSeekExtras(bvid: request.bvid, cid: cid, token: token)
                // 长视频（> 18 分钟）自动后台续拉第 4 段及之后的 v2 全量弹幕，保持与 B 站官网一致。
                let totalSec = Double(playURL.timelength) / 1000.0
                let totalSegs = max(1, min(20, Int(ceil(totalSec / 360.0))))
                if totalSegs > 3 {
                    self.trackTask { [weak self] in
                        let extra = await BiliAPI.getDanmakuSegments(cid: cid, segments: 4...totalSegs)
                        guard let self, token == self.generation, !Task.isCancelled, !extra.isEmpty else { return }
                        self.danmaku = BiliAPI.deduplicateAndSort(self.danmaku + extra)
                        self.danmakuVersion += 1
                        self.refreshDanmakuHeatmap(durationOverride: totalSec)
                        self.refreshLocalAirdrop(durationOverride: totalSec)
                    }
                } else {
                    self.refreshDanmakuHeatmap(durationOverride: totalSec)
                    self.refreshLocalAirdrop(durationOverride: totalSec)
                }
                self.prepareStreamOptions(playURL)
                self.lastPlayURL = playURL
                self.lastReferer = request.referer
                self.lastSubtitles = subtitles
                try await self.start(
                    referer: request.referer, playURL: playURL, startTime: initial, excluding: [],
                    subtitles: subtitles, token: token)
            } catch is CancellationError {
                return
            } catch {
                guard token == self.generation else { return }
                self.status = .failed(error.twinUserMessage)
            }
        }
    }

    /// 正在发送弹幕。
    private(set) var sendingDanmaku = false

    /// 在当前播放位置发一条普通滚动弹幕。成功返回 nil，失败返回 B 站给出的原因。只在用户点“发送”时调用。
    func sendDanmaku(_ text: String) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "内容不能为空" }
        guard text.count <= 100 else { return "弹幕最多 100 个字" }
        guard let request = lastRequest else { return "视频还没加载好" }
        guard !sendingDanmaku else { return nil }
        sendingDanmaku = true
        defer { sendingDanmaku = false }
        let position = currentTime, token = generation
        do {
            try await BiliAPI.sendDanmaku(cid: request.cid, bvid: request.bvid, text: text, progress: position)
            // 立刻在画面上显示自己这条（稍微往后一点，保证还没滚过去）。
            if token == generation {
                danmaku = (danmaku + [DanmakuItem(live: text, time: max(currentTime, position) + 0.4, color: 0xFFFFFF)])
                    .sorted { $0.time < $1.time }
                danmakuVersion += 1
            }
            return nil
        } catch {
            return (error as? BiliError)?.message ?? error.localizedDescription
        }
    }

    /// 给一条弹幕点赞。成功返回 nil，失败返回原因。只在用户从弹幕菜单里选了“点赞”时调用。
    func likeDanmaku(_ item: DanmakuItem) async -> String? {
        guard AccountModel.shared.isLoggedIn else { return "登录后才能点赞弹幕" }
        guard let request = lastRequest, !item.dmid.isEmpty else { return "这条弹幕不能点赞" }
        do {
            try await BiliAPI.likeDanmaku(cid: request.cid, dmid: item.dmid)
            return nil
        } catch {
            return (error as? BiliError)?.message ?? error.localizedDescription
        }
    }

    /// 正在播放下载到本机的文件。
    private(set) var playingLocalFile = false

    private func startLocal(_ file: URL, qualityName name: String, startTime: Double?, token: UInt64) {
        lastPlayURL = nil
        qualityOptions = []
        hasHiRes = false
        hasDolbyAudio = false
        playingLocalFile = true
        codecName = "本地文件"
        qualityName = name.isEmpty ? "已下载" : "已下载 · \(QualityOption.short(name))"
        playingQuality = 0
        let item = AVPlayerItem(url: file)
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, token == self.generation, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.status = .playing
                    self.duration = item.duration.seconds.isFinite ? item.duration.seconds : 0
                    self.publishNowPlaying()
                case .failed:
                    self.status = .failed(item.error?.localizedDescription ?? "本地文件无法播放")
                default:
                    break
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, token == self.generation, self.player.currentItem === item, !self.finished else { return }
                self.finished = true
                self.reportProgress()
                self.onEnded?()
            }
        }
        player.replaceCurrentItem(with: item)
        if let startTime, startTime > 0 {
            player.seek(to: CMTime(seconds: startTime, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        PlaybackCenter.shared.claim(owner: self, pause: { [weak self] in self?.player.pause() }) { [weak self] in self?.stop() }
        player.play()
    }

    /// 高能进度条（B 站官方 PBP 高频曲线）与预览缩略图：后台取，失败就不显示，不影响播放。
    private func loadSeekExtras(bvid: String, cid: UInt64, token: UInt64) {
        guard !bvid.isEmpty else { return }
        trackTask { [weak self] in
            if let d = await BiliAPI.getDanmakuDensity(cid: cid, bvid: bvid), let self, token == self.generation, !Task.isCancelled {
                self.seekExtras.replayCurve = d.values
                self.seekExtras.replayStep = d.step
            }
        }
        trackTask { [weak self] in
            if let shots = await BiliAPI.getVideoShot(bvid: bvid, cid: cid), let self, token == self.generation, !Task.isCancelled {
                self.seekExtras.shots = shots
                VideoShotCache.shared.prefetch(shots)
            }
        }
    }

    /// 根据本地已加载的全量弹幕实时生成平滑弹幕热力图。
    private func refreshDanmakuHeatmap(durationOverride: Double? = nil) {
        let total = durationOverride ?? (duration > 0 ? duration : (lastPlayURL.map { Double($0.timelength) / 1000.0 } ?? 0))
        guard total > 1, !danmaku.isEmpty,
              let map = SeekBarExtras.buildDanmakuHeatmap(from: danmaku, duration: total)
        else { return }
        seekExtras.density = map.values
        seekExtras.densityStep = map.step
    }

    private func start(
        referer: String, playURL: PlayURL, startTime: Double?, excluding: Set<PlaybackSession.Codec>,
        subtitles: [SubtitleTrack] = [], token: UInt64, switching: Bool = false, playIntent: Bool = true
    ) async throws {
        guard token == generation, !Task.isCancelled else { return }
        streamVersion &+= 1
        let version = streamVersion
        let requested = streamOptions
        let session = try await PlaybackSession.make(
            referer: referer, playURL: playURL, startTime: startTime, excluding: excluding, subtitles: subtitles,
            allowHDR: allowHDR(for: requested), options: requested)
        guard token == generation, version == streamVersion, !Task.isCancelled else {
            session.stop()
            return
        }
        // Keep the old player usable while preparing the new stream. A pause or seek during
        // the network wait must still apply to the replacement item.
        let continuing = switching && player.currentItem != nil
        let shouldPlay = continuing
            ? PlaybackControlsModel.shouldPause(status: player.timeControlStatus, rate: player.rate) : playIntent
        let position = continuing ? player.currentTime().seconds : startTime
        let previous = self.session
        self.session = session
        appliedOptions = requested
        playingLocalFile = false
        subtitleTracks = subtitles
        let codecLabel = switch session.codec {
        case .hevc: "HEVC"
        case .avc: "AVC"
        case .av1: "AV1"
        case nil: "MP4"
        }
        codecName = codecLabel + (session.hasHDR ? " · HDR" : "")
        if let q = streamOptions.quality, session.qualities.contains(q) || (session.hasHDR && PlaybackSession.hdrQualityIDs.contains(q)) {
            qualityName = playURL.qualityName(q)
            playingQuality = q
        } else {
            let top = session.qualities.first ?? playURL.quality
            playingQuality = top
            qualityName = streamOptions.quality == nil && session.qualities.count > 1
                ? "自动（\(playURL.qualityName(top))）" : playURL.qualityName(top)
        }
        let item = AVPlayerItem(url: session.masterURL)
        // 阶梯按画质从高到低排列；从第一档（最高画质）起播，并显式放开分辨率上限（8K），
        // 避免 macOS AVPlayer 在窗口模式下按视图逻辑点数把 1080P+/4K 自动压低成 720P 导致画面发糊。
        item.startsOnFirstEligibleVariant = true
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = CGSize(width: 7680, height: 4320)
        item.preferredForwardBufferDuration = PlayerPreferences.forwardBuffer
        // 常速频谱、变速时域：跟 QuickTime 一样变速不变调，2× 时也不走最吃 CPU 的频谱算法。
        item.audioTimePitchAlgorithm = NativePlaybackTuning.timePitchAlgorithm(forRate: PlayerPreferences.savedRate)
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, token == self.generation, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.status = .playing
                    self.duration = item.duration.seconds.isFinite ? item.duration.seconds : 0
                    self.refreshDanmakuHeatmap()
                    self.publishNowPlaying()
                case .failed:
                    // HEVC 起播失败时换 AVC 重建一次；仍失败才报错。
                    if let codec = session.codec, codec != .avc, !excluding.contains(codec), version == self.streamVersion {
                        do {
                            try await self.start(
                                referer: referer, playURL: playURL, startTime: position,
                                excluding: excluding.union([codec]), subtitles: subtitles, token: token, playIntent: shouldPlay)
                        } catch {
                            guard token == self.generation, self.player.currentItem === item, !error.isCancellation else { return }
                            self.status = .failed(error.twinUserMessage)
                        }
                    } else {
                        self.status = .failed(item.error?.localizedDescription ?? "播放失败")
                    }
                default:
                    break
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, token == self.generation, self.player.currentItem === item, !self.finished else { return }
                self.finished = true
                self.reportProgress()
                self.onEnded?()
            }
        }
        player.replaceCurrentItem(with: item)
        previous?.stop()
        if let position, position.isFinite, position > 0, continuing || session.codec == nil {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        }
        PlaybackCenter.shared.claim(owner: self, pause: { [weak self] in self?.player.pause() }) { [weak self] in self?.stop() }
        if shouldPlay { player.play() } else { player.pause() }
    }

    /// 按本稿件提供的流整理菜单，并套用记住的偏好（偏好的清晰度没有时取不高于它的最高一档）。
    private func prepareStreamOptions(_ playURL: PlayURL) {
        let ids = Set(playURL.dash?.video.map(\.id) ?? [playURL.quality])
        qualityOptions = playURL.acceptQuality.filter { ids.contains($0) }
            .map { QualityOption(id: $0, name: playURL.qualityName($0)) }
        supportsAudioOnly = !(playURL.dash?.audio.isEmpty ?? true)
        hasHiRes = playURL.dash?.flac != nil
        hasDolbyAudio = !(playURL.dash?.dolby.isEmpty ?? true)
        let defaults = UserDefaults.standard
        let preferred = defaults.integer(forKey: Self.preferredQualityKey)
        var quality: Int?
        if preferred != 0 {
            if ids.contains(preferred) {
                quality = preferred
            } else {
                // 没有偏好的档：取不高于它的最高 SDR 档。
                quality = qualityOptions.first { !$0.isHDR && $0.id <= preferred }?.id
            }
        }
        let audio = PlaybackSession.AudioChoice(rawValue: defaults.string(forKey: Self.preferredAudioKey) ?? "")
            ?? .standard
        streamOptions = .init(quality: quality, audio: audio)
    }

    /// HDR 档的加入：自动时按设置与屏幕；手动选了 HDR / 杜比视界档时只看屏幕能力；选了 SDR 档时不加。
    private func allowHDR(for options: PlaybackSession.StreamOptions) -> Bool {
        guard let q = options.quality else { return Self.hdrAllowed() }
        guard PlaybackSession.hdrQualityIDs.contains(q) else { return false }
        return AVPlayer.eligibleForHDRPlayback && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
            && (Self.playerScreen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
    }

    /// 切换清晰度（nil 为自动）；记住选择，从当前位置重新起播。
    func selectQuality(_ quality: Int?) {
        UserDefaults.standard.set(quality ?? 0, forKey: Self.preferredQualityKey)
        guard streamOptions.quality != quality else { return }
        streamOptions.quality = quality
        restartStream()
    }

    /// 切换音质；记住选择，从当前位置重新起播。
    func selectAudio(_ audio: PlaybackSession.AudioChoice) {
        UserDefaults.standard.set(audio.rawValue, forKey: Self.preferredAudioKey)
        guard streamOptions.audio != audio else { return }
        streamOptions.audio = audio
        restartStream()
    }

    /// 用同一份播放地址按新选项重建本机 HLS，保持播放位置与播放 / 暂停状态。
    private func restartStream() {
        guard let playURL = lastPlayURL else { return }
        switchTask?.cancel()
        let position = currentTime
        let token = generation
        switchError = nil
        status = .loading
        switchTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await self.start(
                    referer: self.lastReferer, playURL: playURL, startTime: position, excluding: [],
                    subtitles: self.lastSubtitles, token: token, switching: true)
            } catch {
                guard token == self.generation, !Task.isCancelled else { return }
                if self.player.currentItem?.status == .readyToPlay {
                    self.streamOptions = self.appliedOptions
                    self.status = .playing
                    self.switchError = "切换失败，已保留原来的播放设置。\(error.twinUserMessage)"
                } else {
                    self.status = .failed(error.twinUserMessage)
                }
            }
        }
    }

    /// 注入热门/置顶评论用于本地空降与恰饭区间回退识别（仅在远程社区节点无数据时生效）。
    func updateAirdropComments(_ comments: [Comment]) {
        airdropComments = comments
        refreshLocalAirdrop()
    }

    private func loadSponsorSegments(bvid: String, cid: UInt64, token: UInt64) {
        guard SponsorBlock.enabled else { return }
        guard !bvid.isEmpty else {
            sponsorState.applyRemote(nil)
            refreshLocalAirdrop()
            return
        }
        trackTask { [weak self] in
            let remote = await SponsorBlock.bilibiliData(bvid: bvid, cid: cid)
            guard let self, token == self.generation, !Task.isCancelled else { return }
            if self.sponsorState.applyRemote(remote) {
                self.syncSponsorPresentation()
            } else {
                self.refreshLocalAirdrop()
            }
        }
    }

    private func refreshLocalAirdrop(durationOverride: Double? = nil) {
        guard SponsorBlock.enabled else { return }
        guard sponsorState.remoteResolved, !sponsorState.hasRemoteData else { return }
        guard !danmaku.isEmpty || !airdropComments.isEmpty else { return }
        let dur: Double? = durationOverride ?? (duration > 0 ? duration : nil)
        let data = BiliLocalAirdropDetector.detect(danmaku: danmaku, comments: airdropComments, duration: dur)
        if sponsorState.applyLocalFallback(data) {
            syncSponsorPresentation()
        }
    }

    private func syncSponsorPresentation() {
        sponsorHighlight = sponsorState.engine.activeHighlight(at: currentTime)
        seekExtras.segments = sponsorState.engine.segments.filter { $0.category.mode != .off }.map {
            .init(from: $0.from, to: $0.to, color: $0.category.color, title: $0.category.title)
        }
    }

    /// 空降助手：进入“自动跳过”片段时跳到片段末尾并提示（可撤销）；“显示按钮”片段里提供手动跳过。每段只自动跳一次。
    private func skipSponsorIfNeeded() {
        let nextHighlight = sponsorState.engine.activeHighlight(at: currentTime)
        if nextHighlight != sponsorHighlight { sponsorHighlight = nextHighlight }
        switch sponsorState.engine.evaluate(at: currentTime) {
        case .autoSkip(let seg):
            let from = currentTime
            manualSkip = nil
            seek(to: seg.to)
            showSkipNotice("已跳过\(seg.category.title)", undoTo: from)
        case .manualPrompt(let seg):
            if manualSkip != seg { manualSkip = seg }
        case .none:
            if manualSkip != nil { manualSkip = nil }
        }
    }

    /// 手动跳过当前片段。
    func skipCurrentSegment() {
        guard let seg = manualSkip else { return }
        sponsorState.engine.markHandled(seg)
        manualSkip = nil
        let from = currentTime
        seek(to: seg.to)
        showSkipNotice("已跳过\(seg.category.title)", undoTo: from)
    }

    /// 一键空降到社区标注的高能空降点。
    func jumpToHighlight() {
        guard let highlight = sponsorHighlight else { return }
        let from = currentTime
        sponsorHighlight = nil
        seek(to: highlight.time)
        showSkipNotice("已空降至 \(TwinFormat.sec2Time(Int(highlight.time)))", undoTo: from)
    }

    /// 撤销刚才的跳过：回到跳过前的位置（这一段不会再自动跳）。
    func undoSkip() {
        guard let notice = skipNotice else { return }
        skipNotice = nil
        seek(to: notice.undoTo)
    }

    private func showSkipNotice(_ title: String, undoTo: Double) {
        skipNotice = (title, undoTo)
        skipNoticeTask?.cancel()
        skipNoticeTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            skipNotice = nil
        }
    }

    /// 跳过片头片尾，对应 wiliwili 的“跳过片头片尾”。每段只跳一次（用户手动拖回片头时不再强跳）。
    private func skipClipIfNeeded() {
        guard !clipRanges.isEmpty, UserDefaults.standard.bool(forKey: AppSettings.Key.skipClips) else { return }
        for (i, clip) in clipRanges.enumerated() where !skippedClips.contains(i) && clip.end > clip.start {
            guard currentTime >= Double(clip.start), currentTime < Double(clip.end) - 1 else { continue }
            skippedClips.insert(i)
            if clip.clipType == "CLIP_TYPE_ED", Double(clip.end) >= duration - 2 {
                // 片尾一直到结尾：直接按“播放结束”处理（接下一集等）。
                finished = true
                recordLocalProgress()
                onEnded?()
            } else {
                seek(to: Double(clip.end))
            }
        }
    }

    private func reportProgress() {
        lastReportWallTime = CACurrentMediaTime()
        recordLocalProgress()
        guard playbackAccount == AccountModel.shared.sessionVersion else { return }
        // 兴趣画像的观看完成度：只记在本机，与“上报播放记录”开关无关。
        if duration > 0, currentTime > 1 { watchTracker?(currentTime / duration) }
        guard let reporter = progressReporter, UserDefaults.standard.bool(forKey: AppSettings.Key.reportHistory),
            currentTime > 1
        else { return }
        let progress = Int(currentTime), total = Int(duration)
        let account = playbackAccount
        Task {
            guard account == AccountModel.shared.sessionVersion, AccountModel.shared.isLoggedIn else { return }
            await reporter(progress, total)
        }
    }

    /// HDR 档的加入条件：设置打开、系统允许 HDR 播放、主屏支持 EDR（最大亮度倍数大于 1）、不在低电量模式。
    /// 播放器所在的屏幕（参考 BiliPai：按播放画面实际所在的显示器判断 HDR 能力）。
    /// 不能只用 NSScreen.main：App 在后台、没有 key 窗口时它可能是 nil，HDR 档会被悄悄去掉。
    static var playerScreen: NSScreen? {
        NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })?.screen
            ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func hdrAllowed() -> Bool {
        UserDefaults.standard.bool(forKey: AppSettings.Key.hdr) && AVPlayer.eligibleForHDRPlayback
            && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
            && (Self.playerScreen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    var isHDR: Bool { session?.hasHDR ?? false }
    /// 正在播的是 HDR / 杜比视界档。
    var playingIsHDR: Bool { PlaybackSession.hdrQualityIDs.contains(playingQuality) }

    private func cancelSubtitleJobs() {
        var seen = Set<ObjectIdentifier>()
        for track in lastSubtitles {
            guard let job = track.translation?.job, seen.insert(ObjectIdentifier(job)).inserted else { continue }
            Task { await job.cancel() }
        }
        lastSubtitles = []
    }

    func stop() {
        PlayerHDRState.shared.active = false
        reportProgress()
        progressStore = nil
        playbackAccount = -1
        // 让还在路上的取流、起播结果全部作废并立刻取消在途网络任务。
        generation &+= 1
        switchTask?.cancel()
        switchTask = nil
        switchError = nil
        cancelActiveTasks()
        PlaybackCenter.shared.release(owner: self)
        NowPlaying.clear(player: player)
        itemObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        skipNoticeTask?.cancel()
        skipNoticeTask = nil
        cancelSubtitleJobs()
        player.pause()
        player.replaceCurrentItem(with: nil)
        session?.stop()
        session = nil
        lastRequest = nil
        lastPlayURL = nil
        lastReferer = ""
        playingLocalFile = false
        supportsAudioOnly = false
        appliedOptions = .init()
        streamOptions = .init()
        qualityOptions = []
        hasHiRes = false
        hasDolbyAudio = false
        qualityName = ""
        playingQuality = 0
        codecName = ""
        subtitleTracks = []
        status = .idle
        currentTime = 0
        if duration != 0 { duration = 0 }
    }

    func togglePlay() {
        if PlaybackControlsModel.shouldPause(status: player.timeControlStatus, rate: player.rate) { player.pause() }
        else { player.play() }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        finished = false
        let target = min(max(0, seconds), duration > 0 ? duration : max(0, seconds))
        player.currentItem?.cancelPendingSeeks()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
