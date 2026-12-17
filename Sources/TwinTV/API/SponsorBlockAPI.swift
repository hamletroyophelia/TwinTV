import CryptoKit
import Foundation
import Observation

/// 空降助手（双平台统一）：
/// - 哔哩哔哩：BilibiliSponsorBlock（bsbsb.top）
/// - YouTube：SponsorBlock（sponsor.ajay.app）
/// 隐私：仅发送视频 ID 的 SHA-256 前 4 位（k-匿名查询），在本地按视频 ID 与分 P（cid）精确筛选。
enum SponsorBlock {
    enum Category: String, CaseIterable, Identifiable, Sendable {
        case sponsor
        case selfpromo
        case interaction
        case intro
        case outro
        case preview
        case filler
        case musicOfftopic = "music_offtopic"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .sponsor: "广告推广"
            case .selfpromo: "自我推广"
            case .interaction: "三连 / 订阅提醒"
            case .intro: "片头"
            case .outro: "片尾"
            case .preview: "预告 / 回顾"
            case .filler: "闲聊离题"
            case .musicOfftopic: "非音乐片段"
            }
        }

        /// 进度条标记颜色（与 SponsorBlock 惯例一致）。
        var color: UInt32 {
            switch self {
            case .sponsor: 0x00D400
            case .selfpromo: 0xFFFF00
            case .interaction: 0xCC00FF
            case .intro: 0x00FFFF
            case .outro: 0x0202ED
            case .preview: 0x008FD6
            case .filler: 0x7300FF
            case .musicOfftopic: 0xFF9900
            }
        }

        var key: String { "sponsorblock.\(rawValue)" }

        /// 默认：广告与自我推广自动跳过，片头片尾、互动提醒与非音乐片段显示“跳过”按钮，其余不处理。
        var defaultMode: Mode {
            switch self {
            case .sponsor, .selfpromo: .auto
            case .interaction, .intro, .outro, .musicOfftopic: .manual
            case .preview, .filler: .off
            }
        }

        var mode: Mode { Mode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? defaultMode }
    }

    enum Mode: String, CaseIterable, Sendable {
        case auto, manual, off
        var title: String {
            switch self {
            case .auto: "自动跳过"
            case .manual: "显示跳过按钮"
            case .off: "不处理"
            }
        }
    }

    struct Segment: Sendable, Equatable {
        let category: Category
        let from: Double
        let to: Double
    }

    /// 社区标注的“高能空降点”（POI / Highlight），可一键空降到正片核心位置。
    struct Highlight: Sendable, Equatable {
        let time: Double
        let title: String
    }

    struct VideoData: Sendable, Equatable {
        var segments: [Segment] = []
        var highlight: Highlight? = nil
    }

    static let enabledKey = "sponsorblock.enabled"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// 一次对空降服务的访问结果。404 要看正文：JSON 表示这枚哈希前缀没有片段，HTML 表示路由已经没了。
    enum Server: Equatable, Sendable {
        case online
        case discontinued
        case unreachable
    }

    static func classifyServer(status: Int, body: Data) -> Server {
        if (200..<300).contains(status) { return .online }
        if status == 404 || status == 410 {
            return looksLikeJSON(body) ? .online : .discontinued
        }
        return .unreachable
    }

    private static func looksLikeJSON(_ body: Data) -> Bool {
        guard let first = body.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }) else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }

    static func registerDefaults() {
        var d: [String: Any] = [enabledKey: true]
        for c in Category.allCases { d[c.key] = c.defaultMode.rawValue }
        UserDefaults.standard.register(defaults: d)
    }

    /// 计算视频 ID 的 SHA-256 4 位十六进制前缀（k-匿名查询用）。
    static func hashPrefix(for videoID: String) -> String {
        let hash = SHA256.hash(data: Data(videoID.utf8)).map { String(format: "%02x", $0) }.joined()
        return String(hash.prefix(4))
    }

    /// 解析 BilibiliSponsorBlock 与 SponsorBlock 返回的 k-匿名 JSON 响应。
    static func parseVideoData(data: Data, videoID: String, cid: UInt64? = nil) -> VideoData {
        struct Video: Decodable {
            struct Seg: Decodable {
                var cid: String?
                var category: String
                var actionType: String?
                var segment: [Double]
            }
            var videoID: String
            var segments: [Seg]
        }
        guard let videos = try? JSONDecoder().decode([Video].self, from: data),
            let video = videos.first(where: { $0.videoID == videoID })
        else { return VideoData() }

        var segments: [Segment] = []
        var highlight: Highlight?
        for s in video.segments {
            if let cid, let segCid = s.cid, !segCid.isEmpty, segCid != String(cid) { continue }
            let action = s.actionType ?? "skip"
            if (action == "poi" || s.category == "poi_highlight"), let point = s.segment.first, point > 1 {
                if highlight == nil {
                    highlight = Highlight(time: point, title: "高能空降点")
                }
                continue
            }
            guard action == "skip", s.segment.count == 2, s.segment[1] > s.segment[0],
                let category = Category(rawValue: s.category)
            else { continue }
            segments.append(Segment(category: category, from: s.segment[0], to: s.segment[1]))
        }
        segments.sort { $0.from < $1.from }
        return VideoData(segments: segments, highlight: highlight)
    }

    /// B 站社区服务 bsbsb.top 已于 2026 年 12 月 4 日彻底停服；
    /// B 站现已切换为 `BiliLocalAirdropDetector`（本地弹幕 + 评论识别），此处不再向已停服域名发网络请求。
    static func bilibiliData(bvid: String, cid: UInt64) async -> VideoData {
        await SponsorBlockHealth.shared.note(.discontinued)
        return VideoData()
    }

    /// B 站原外部服务已停服，直接返回 `.discontinued` 避免无效探测请求。
    static func probeBilibili() async -> Server {
        await SponsorBlockHealth.shared.note(.discontinued)
        return .discontinued
    }

    private static func fetchBilibili(_ url: URL, videoID: String, cid: UInt64) async -> VideoData {
        let status = await fetchBilibiliStatus(url)
        guard status.server == .online, let data = status.body, (200..<300).contains(status.code) else { return VideoData() }
        return parseVideoData(data: data, videoID: videoID, cid: cid)
    }

    private static func fetchBilibiliStatus(_ url: URL) async -> (server: Server, code: Int, body: Data?) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, http) = try? await NetClient.response(request) else { return (.unreachable, 0, nil) }
        let server = classifyServer(status: http.statusCode, body: data)
        await SponsorBlockHealth.shared.note(server)
        return (server, http.statusCode, data)
    }

    /// 兼容旧调用：只返回 B 站可跳过片段。
    static func segments(bvid: String, cid: UInt64) async -> [Segment] {
        await bilibiliData(bvid: bvid, cid: cid).segments
    }

    /// 取 YouTube 视频的空降片段与高能空降点（sponsor.ajay.app，k-匿名查询）。
    static func youtubeData(videoID: String) async -> VideoData {
        guard !videoID.isEmpty else { return VideoData() }
        let prefix = hashPrefix(for: videoID)
        var components = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments/\(prefix)")
        let categories = Category.allCases.map(\.rawValue) + ["poi_highlight"]
        let categoriesJSON = (try? JSONSerialization.data(withJSONObject: categories))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"sponsor\",\"selfpromo\",\"interaction\",\"intro\",\"outro\"]"
        components?.queryItems = [
            URLQueryItem(name: "categories", value: categoriesJSON),
            URLQueryItem(name: "actionTypes", value: "[\"skip\",\"poi\"]"),
        ]
        guard let url = components?.url else { return VideoData() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, _) = await NetClient.fetch(request) else { return VideoData() }
        return parseVideoData(data: data, videoID: videoID, cid: nil)
    }
}

/// B 站空降服务是否还在。设置页和播放器共用这一份，避免每条视频都去打一个已经下线的地址。
@MainActor
@Observable
final class SponsorBlockHealth {
    static let shared = SponsorBlockHealth()
    /// nil：还没确认。false：接口下线。true：还能返回 JSON。
    private(set) var bilibiliUp: Bool?
    private var probe: Task<Void, Never>?

    var bilibiliDiscontinued: Bool { bilibiliUp == false }

    func note(_ server: SponsorBlock.Server) {
        switch server {
        case .online: bilibiliUp = true
        case .discontinued: bilibiliUp = false
        case .unreachable: break
        }
    }

    func probeIfNeeded() {
        guard bilibiliUp == nil, probe == nil else { return }
        probe = Task { [weak self] in
            let server = await SponsorBlock.probeBilibili()
            self?.note(server)
            self?.probe = nil
        }
    }
}

/// 跨平台共用的空降跳过状态机（B 站与 YouTube 播放器共用，纯值类型便于单元测试）。
struct SponsorSkipEngine: Sendable, Equatable {
    enum Evaluation: Equatable, Sendable {
        case none
        case autoSkip(segment: SponsorBlock.Segment)
        case manualPrompt(segment: SponsorBlock.Segment)
    }

    private(set) var segments: [SponsorBlock.Segment] = []
    private(set) var highlight: SponsorBlock.Highlight?
    private var handledIndices: Set<Int> = []

    mutating func reset(with data: SponsorBlock.VideoData = .init()) {
        segments = data.segments
        highlight = data.highlight
        handledIndices.removeAll()
    }

    /// 在当前播放时间评估是否需要自动跳过或展示手动跳过按钮；每段最多自动跳过一次。
    mutating func evaluate(
        at currentTime: Double,
        enabled: Bool = SponsorBlock.enabled,
        modeFor: (SponsorBlock.Category) -> SponsorBlock.Mode = { $0.mode }
    ) -> Evaluation {
        guard enabled, !segments.isEmpty else { return .none }
        var manualCandidate: SponsorBlock.Segment?
        for (index, seg) in segments.enumerated() where currentTime >= seg.from && currentTime < seg.to - 0.5 {
            switch modeFor(seg.category) {
            case .auto where !handledIndices.contains(index):
                handledIndices.insert(index)
                return .autoSkip(segment: seg)
            case .manual:
                if manualCandidate == nil { manualCandidate = seg }
            default:
                break
            }
        }
        if let manualCandidate { return .manualPrompt(segment: manualCandidate) }
        return .none
    }

    /// 标记指定片段为已处理（例如手动跳过后避免再次自动触发）。
    mutating func markHandled(_ segment: SponsorBlock.Segment) {
        if let idx = segments.firstIndex(of: segment) {
            handledIndices.insert(idx)
        }
    }

    /// 是否应该展示“空降高能点”按钮（存在高能点且当前时间在它之前至少 2 秒）。
    func activeHighlight(at currentTime: Double, enabled: Bool = SponsorBlock.enabled) -> SponsorBlock.Highlight? {
        guard enabled, let highlight, currentTime < highlight.time - 2 else { return nil }
        return highlight
    }
}
