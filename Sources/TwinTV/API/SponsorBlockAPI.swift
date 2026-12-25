import CryptoKit
import Foundation
import Observation

/// 空降助手（双平台统一）：
/// - 哔哩哔哩：Re:BilibiliSponsorBlock 社区空降节点（自动发现、择优与故障切换；无数据时回退本地弹幕/评论识别）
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

    struct Segment: Sendable, Equatable, Hashable {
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

        var isEmpty: Bool { segments.isEmpty && highlight == nil }
    }

    enum ServerRole: String, Codable, Sendable, Equatable {
        case primary
        case mirror
    }

    struct ServerNode: Sendable, Equatable, Hashable {
        let url: String
        let role: ServerRole
        var audited: Bool
        var ipStack: String = ""
        var region: String = ""
        var name: String = ""
    }

    static let officialMirrorNodesURL = URL(string: "https://bsb.prts.cc/api/mirror/nodes")!
    static let communityServerConfigURL = URL(string: "https://nkbe.top/bilisponsorblock/servers.v4.json")!
    static let githubServerConfigURL = URL(string: "https://raw.githubusercontent.com/BilibiliSponsorBlock/server_list/main/data/servers.json")!

    static let builtInPrimaryURLs: [String] = [
        "https://bsb.prts.cc",
        "https://bsb.mugendaimewtype.com",
    ]

    static let builtInAuditedMirrorURLs: [String] = [
        "https://bsb.tongle.dev",
        "https://bsb.wufeng.site",
        "https://bsb.liangyixiao.top",
        "https://mirror.yqu.moe",
    ]

    static let builtInNodes: [ServerNode] =
        builtInPrimaryURLs.map { ServerNode(url: $0, role: .primary, audited: true) }
        + builtInAuditedMirrorURLs.map { ServerNode(url: $0, role: .mirror, audited: true) }

    /// 规范化社区服务器地址：去空白与末尾斜杠，要求 http/https 且包含合法主机名。
    static func normalizeServerURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty,
            let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            let host = url.host, !host.isEmpty
        else { return nil }
        return trimmed
    }

    /// 解析官方审核节点列表（`/api/mirror/nodes`），过滤掉 `online == false || ready == false` 的节点。
    static func parseOfficialMirrorNodes(_ data: Data) -> [ServerNode]? {
        struct Payload: Decodable {
            struct Entry: Decodable {
                var url: String?
                var domain: String?
                var type: String?
                var role: String?
                var name: String?
                var online: Bool?
                var ready: Bool?
            }
            var nodes: [Entry]
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        var result: [ServerNode] = []
        for entry in payload.nodes {
            if entry.online == false || entry.ready == false { continue }
            let rawURL: String
            if let u = entry.url, !u.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawURL = u
            } else if let d = entry.domain?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                rawURL = d.hasPrefix("http://") || d.hasPrefix("https://") ? d : "https://\(d)"
            } else {
                continue
            }
            guard let normalized = normalizeServerURL(rawURL) else { continue }
            let rawRole = (entry.type ?? entry.role ?? "mirror").lowercased()
            let role: ServerRole = rawRole == "primary" ? .primary : .mirror
            result.append(ServerNode(
                url: normalized,
                role: role,
                audited: true,
                name: entry.name ?? ""))
        }
        return result
    }

    /// 解析社区推荐节点列表（nkbe.top `servers.v4.json` 与 GitHub `server_list/data/servers.json`）。
    static func parseCommunityServerList(_ data: Data) -> [ServerNode]? {
        struct Payload: Decodable {
            struct Entry: Decodable {
                var url: String
                var role: String?
                var region: String?
                var mode: String?
                var ipStack: String?
            }
            var servers: [Entry]
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        var result: [ServerNode] = []
        for entry in payload.servers {
            guard let normalized = normalizeServerURL(entry.url) else { continue }
            let role: ServerRole = (entry.role?.lowercased() == "primary") ? .primary : .mirror
            result.append(ServerNode(
                url: normalized,
                role: role,
                audited: false,
                ipStack: entry.ipStack ?? "",
                region: entry.region ?? ""))
        }
        return result
    }

    /// 合并并排序社区节点：按规范化 URL 去重（`primary` 覆盖 `mirror`，保留 `audited`），
    /// 优先级：主节点 > 已审核在线镜像 > 普通镜像 > 仅 IPv6 节点。
    static func mergeAndRankNodes(
        official: [ServerNode],
        community: [ServerNode],
        builtIn: [ServerNode] = builtInNodes
    ) -> [ServerNode] {
        var order: [String] = []
        var byURL: [String: ServerNode] = [:]

        func merge(_ node: ServerNode) {
            guard let normalized = normalizeServerURL(node.url) else { return }
            if var existing = byURL[normalized] {
                let role: ServerRole = (existing.role == .primary || node.role == .primary) ? .primary : .mirror
                existing = ServerNode(
                    url: normalized,
                    role: role,
                    audited: existing.audited || node.audited,
                    ipStack: existing.ipStack.isEmpty ? node.ipStack : existing.ipStack,
                    region: existing.region.isEmpty ? node.region : existing.region,
                    name: existing.name.isEmpty ? node.name : existing.name)
                byURL[normalized] = existing
            } else {
                order.append(normalized)
                byURL[normalized] = ServerNode(
                    url: normalized,
                    role: node.role,
                    audited: node.audited,
                    ipStack: node.ipStack,
                    region: node.region,
                    name: node.name)
            }
        }

        // 先保留内置主节点顺序，再合并在线发现结果；若远程均为空则回退全部内置节点。
        let fallback = (official.isEmpty && community.isEmpty)
            ? builtIn
            : builtIn.filter { $0.role == .primary }
        for n in fallback { merge(n) }
        for n in official { merge(n) }
        for n in community { merge(n) }

        let indexed = order.enumerated().compactMap { idx, url in byURL[url].map { (idx, $0) } }
        return indexed.sorted { lhs, rhs in
            let a = lhs.1, b = rhs.1
            if a.role != b.role { return a.role == .primary }
            if a.audited != b.audited { return a.audited }
            let aIPv6Only = a.ipStack.caseInsensitiveCompare("IPv6") == .orderedSame
            let bIPv6Only = b.ipStack.caseInsensitiveCompare("IPv6") == .orderedSame
            if aIPv6Only != bIPv6Only { return !aIPv6Only }
            return lhs.0 < rhs.0
        }.map(\.1)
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
    /// 若响应不是合法的 k-匿名 JSON 数组（如 HTML 错误页），返回 `nil` 供路由层判定节点故障并切换。
    static func decodeVideoData(data: Data, videoID: String, cid: UInt64? = nil) -> VideoData? {
        struct FlexibleCID: Decodable {
            let value: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if container.decodeNil() {
                    value = nil
                } else if let str = try? container.decode(String.self) {
                    value = str
                } else if let intVal = try? container.decode(UInt64.self) {
                    value = String(intVal)
                } else {
                    value = nil
                }
            }
        }
        struct Video: Decodable {
            struct Seg: Decodable {
                var UUID: String?
                var cid: FlexibleCID?
                var category: String
                var actionType: String?
                var segment: [Double]
                var description: String?
                var locked: Int?
                var videoDuration: Double?
                var votes: Int?
            }
            var videoID: String
            var segments: [Seg]
        }
        guard let videos = try? JSONDecoder().decode([Video].self, from: data) else { return nil }
        let matched = videos.filter { $0.videoID == videoID }
        guard !matched.isEmpty else { return VideoData() }

        var segments: [Segment] = []
        var highlight: Highlight?
        for video in matched {
            for s in video.segments {
                if let cid, let segCid = s.cid?.value, !segCid.isEmpty, segCid != String(cid) { continue }
                let action = (s.actionType ?? "skip").lowercased()
                if action == "full" { continue }
                if (action == "poi" || s.category == "poi_highlight"), let point = s.segment.first, point > 1 {
                    if highlight == nil {
                        highlight = Highlight(time: point, title: "高能空降点")
                    }
                    continue
                }
                guard action == "skip", s.segment.count >= 2, s.segment[1] > s.segment[0],
                    let category = Category(rawValue: s.category)
                else { continue }
                segments.append(Segment(category: category, from: s.segment[0], to: s.segment[1]))
            }
        }
        segments.sort { $0.from < $1.from }
        return VideoData(segments: segments, highlight: highlight)
    }

    /// 解析 BilibiliSponsorBlock 与 SponsorBlock 返回的 k-匿名 JSON 响应（非法 JSON 时返回空）。
    static func parseVideoData(data: Data, videoID: String, cid: UInt64? = nil) -> VideoData {
        decodeVideoData(data: data, videoID: videoID, cid: cid) ?? VideoData()
    }

    /// 取 B 站视频的 Re:BilibiliSponsorBlock 社区空降片段与高能空降点（自动发现节点与故障切换）。
    static func bilibiliData(bvid: String, cid: UInt64) async -> VideoData {
        await BilibiliSponsorRouter.shared.fetchVideoData(bvid: bvid, cid: cid) ?? VideoData()
    }

    /// 探测 B 站 Re:BilibiliSponsorBlock 社区节点是否可用（`/api/ready`）。
    static func probeBilibili() async -> Server {
        await BilibiliSponsorRouter.shared.probe()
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

/// Re:BilibiliSponsorBlock 社区节点路由器：自动拉取并缓存节点列表、熔断退避与多节点故障切换。
actor BilibiliSponsorRouter {
    typealias Transport = @Sendable (URLRequest) async -> (statusCode: Int, body: Data)?

    static let shared = BilibiliSponsorRouter()

    private struct NodeHealthState {
        var failureCount = 0
        var backoffUntil: Date?
        var lastProbeAt: Date?
        var recoverySuccesses = 0
    }

    private static let discoverySuccessTTL: TimeInterval = 6 * 3600
    private static let discoveryFailureRetryTTL: TimeInterval = 15 * 60
    private static let discoveryTimeout: TimeInterval = 10
    private static let discoveryMaxBytes = 65_536
    private static let hashLookupTimeout: TimeInterval = 6
    private static let recoveryProbeInterval: TimeInterval = 5 * 60
    private static let recoveryRequiredSuccesses = 2
    private static let backoffSteps: [TimeInterval] = [15 * 60, 3600, 6 * 3600, 24 * 3600]

    private let transport: Transport
    private let now: @Sendable () -> Date
    private let useJitter: Bool
    private let recordHealth: Bool

    private(set) var nodes: [SponsorBlock.ServerNode]
    private(set) var activeNodeURL: String?
    private var healthByURL: [String: NodeHealthState] = [:]
    private var lastDiscoveryAt: Date?
    private var lastDiscoverySucceeded = false
    private var roundRobinIndex = 0

    init(
        initialNodes: [SponsorBlock.ServerNode] = SponsorBlock.builtInNodes,
        transport: @escaping Transport = BilibiliSponsorRouter.defaultTransport,
        now: @escaping @Sendable () -> Date = Date.init,
        useJitter: Bool = true,
        recordHealth: Bool = true
    ) {
        self.nodes = initialNodes
        self.transport = transport
        self.now = now
        self.useJitter = useJitter
        self.recordHealth = recordHealth
    }

    private static let defaultTransport: Transport = { request in
        guard let (data, http) = try? await NetClient.response(request) else { return nil }
        return (http.statusCode, data)
    }

    /// 刷新并缓存社区节点列表（官方审核节点 + nkbe.top，失败时回退 GitHub 列表与内置节点）。
    func refreshServerListIfNeeded(force: Bool = false) async {
        let currentTime = now()
        if !force, let last = lastDiscoveryAt {
            let ttl = lastDiscoverySucceeded ? Self.discoverySuccessTTL : Self.discoveryFailureRetryTTL
            if currentTime.timeIntervalSince(last) < ttl { return }
        }

        async let officialTask = fetchServerListData(SponsorBlock.officialMirrorNodesURL)
        async let communityTask = fetchCommunityServerListData()
        let (officialData, communityData) = await (officialTask, communityTask)

        let officialNodes = officialData.flatMap { SponsorBlock.parseOfficialMirrorNodes($0) } ?? []
        let communityNodes = communityData.flatMap { SponsorBlock.parseCommunityServerList($0) } ?? []

        lastDiscoveryAt = currentTime
        lastDiscoverySucceeded = !officialNodes.isEmpty || !communityNodes.isEmpty
        if lastDiscoverySucceeded || nodes.isEmpty {
            nodes = SponsorBlock.mergeAndRankNodes(official: officialNodes, community: communityNodes)
        }
    }

    private func fetchCommunityServerListData() async -> Data? {
        if let data = await fetchServerListData(SponsorBlock.communityServerConfigURL),
            SponsorBlock.parseCommunityServerList(data) != nil
        {
            return data
        }
        return await fetchServerListData(SponsorBlock.githubServerConfigURL)
    }

    private func fetchServerListData(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.discoveryTimeout
        guard let response = await transport(request),
            (200..<300).contains(response.statusCode),
            response.body.count <= Self.discoveryMaxBytes
        else { return nil }
        return response.body
    }

    /// 按 k-匿名协议查询 B 站空降片段（`GET <base>/api/skipSegments/<4-hex>`，不附加任何 query 参数）。
    /// 返回 `nil` 表示所有节点均失败/不可达；返回空 `VideoData()` 表示节点健康但该视频暂无标注。
    func fetchVideoData(bvid: String, cid: UInt64) async -> SponsorBlock.VideoData? {
        guard !bvid.isEmpty else { return SponsorBlock.VideoData() }
        await refreshServerListIfNeeded()
        await maybeProbeHigherPriorityRecovery()

        let prefix = SponsorBlock.hashPrefix(for: bvid)
        let candidates = candidateNodes()
        guard !candidates.isEmpty else { return nil }

        for node in candidates {
            guard let url = URL(string: "\(node.url)/api/skipSegments/\(prefix)") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = Self.hashLookupTimeout

            guard let response = await transport(request) else {
                recordFailure(for: node.url)
                continue
            }
            if response.statusCode == 404 {
                recordSuccess(for: node.url)
                if recordHealth { await SponsorBlockHealth.shared.note(.online) }
                return SponsorBlock.VideoData()
            }
            if (200..<300).contains(response.statusCode),
                let decoded = SponsorBlock.decodeVideoData(data: response.body, videoID: bvid, cid: cid)
            {
                recordSuccess(for: node.url)
                if recordHealth { await SponsorBlockHealth.shared.note(.online) }
                return decoded
            }
            // 网络超时/408/5xx/非法 JSON/其他错误：记退避并切换下一个节点。
            recordFailure(for: node.url)
        }

        if recordHealth { await SponsorBlockHealth.shared.note(.unreachable) }
        return nil
    }

    /// 通过 `/api/ready` 探测社区节点健康状态。
    func probe() async -> SponsorBlock.Server {
        await refreshServerListIfNeeded()
        for node in candidateNodes() {
            if await probeReady(node.url) {
                recordSuccess(for: node.url)
                if recordHealth { await SponsorBlockHealth.shared.note(.online) }
                return .online
            }
            recordFailure(for: node.url)
        }
        if recordHealth { await SponsorBlockHealth.shared.note(.unreachable) }
        return .unreachable
    }

    private func probeReady(_ baseURL: String) async -> Bool {
        guard let url = URL(string: "\(baseURL)/api/ready") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.hashLookupTimeout
        guard let response = await transport(request) else { return false }
        return response.statusCode == 200
    }

    /// 若当前活跃节点不是最高优先级，且更高优先级节点退避已到期，每 5 分钟探测 `/api/ready`，连续 2 次成功后恢复主节点。
    private func maybeProbeHigherPriorityRecovery() async {
        guard let active = activeNodeURL,
            let activeIdx = nodes.firstIndex(where: { $0.url == active }),
            activeIdx > 0
        else { return }

        let currentTime = now()
        for node in nodes[0..<activeIdx] {
            var state = healthByURL[node.url] ?? NodeHealthState()
            if let until = state.backoffUntil, until > currentTime { continue }
            if let lastProbe = state.lastProbeAt, currentTime.timeIntervalSince(lastProbe) < Self.recoveryProbeInterval {
                continue
            }
            state.lastProbeAt = currentTime
            healthByURL[node.url] = state
            if await probeReady(node.url) {
                var updated = healthByURL[node.url] ?? state
                updated.recoverySuccesses += 1
                if updated.recoverySuccesses >= Self.recoveryRequiredSuccesses {
                    updated.failureCount = 0
                    updated.backoffUntil = nil
                    updated.recoverySuccesses = 0
                    activeNodeURL = node.url
                }
                healthByURL[node.url] = updated
                return
            } else {
                recordFailure(for: node.url)
            }
        }
    }

    private func candidateNodes() -> [SponsorBlock.ServerNode] {
        guard !nodes.isEmpty else { return [] }
        let currentTime = now()
        var healthy = nodes.filter { node in
            guard let until = healthByURL[node.url]?.backoffUntil else { return true }
            return until <= currentTime
        }
        if !healthy.isEmpty {
            if let active = activeNodeURL, let idx = healthy.firstIndex(where: { $0.url == active }), idx > 0 {
                let activeNode = healthy.remove(at: idx)
                healthy.insert(activeNode, at: 0)
            }
            return healthy
        }
        // 所有节点都处于退避期时，轮询起始下标避免永久卡死。
        let start = roundRobinIndex % nodes.count
        roundRobinIndex &+= 1
        return Array(nodes[start...]) + Array(nodes[..<start])
    }

    private func recordSuccess(for url: String) {
        var state = healthByURL[url] ?? NodeHealthState()
        state.failureCount = 0
        state.backoffUntil = nil
        state.recoverySuccesses = 0
        healthByURL[url] = state
        activeNodeURL = url
    }

    private func recordFailure(for url: String) {
        var state = healthByURL[url] ?? NodeHealthState()
        let stepIndex = min(state.failureCount, Self.backoffSteps.count - 1)
        let baseDelay = Self.backoffSteps[stepIndex]
        let delay = useJitter ? baseDelay * Double.random(in: 0.9...1.1) : baseDelay
        state.failureCount += 1
        state.backoffUntil = now().addingTimeInterval(delay)
        state.recoverySuccesses = 0
        healthByURL[url] = state
        if activeNodeURL == url {
            activeNodeURL = nil
        }
    }
}

/// B 站空降服务健康状态。
@MainActor
@Observable
final class SponsorBlockHealth {
    static let shared = SponsorBlockHealth()
    /// nil：还没确认。false：接口下线。true：节点可用。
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
    private var handledSegments: Set<SponsorBlock.Segment> = []

    /// 切换新视频时调用：替换片段并清空已处理记录。
    mutating func reset(with data: SponsorBlock.VideoData = .init()) {
        segments = data.segments
        highlight = data.highlight
        handledSegments.removeAll()
    }

    /// 同一视频内增量更新片段（如远程数据到达或本地弹幕/评论补充），保留已自动/手动跳过记录不重复触发。
    mutating func update(with data: SponsorBlock.VideoData) {
        segments = data.segments
        highlight = data.highlight
    }

    private func isHandled(_ segment: SponsorBlock.Segment) -> Bool {
        if handledSegments.contains(segment) { return true }
        return handledSegments.contains { handled in
            handled.category == segment.category
                && abs(handled.from - segment.from) <= 5.0
                && abs(handled.to - segment.to) <= 5.0
        }
    }

    /// 在当前播放时间评估是否需要自动跳过或展示手动跳过按钮；每段最多自动跳过一次。
    mutating func evaluate(
        at currentTime: Double,
        enabled: Bool = SponsorBlock.enabled,
        modeFor: (SponsorBlock.Category) -> SponsorBlock.Mode = { $0.mode }
    ) -> Evaluation {
        guard enabled, !segments.isEmpty else { return .none }
        var manualCandidate: SponsorBlock.Segment?
        for seg in segments where currentTime >= seg.from && currentTime < seg.to - 0.5 {
            switch modeFor(seg.category) {
            case .auto where !isHandled(seg):
                handledSegments.insert(seg)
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
        handledSegments.insert(segment)
    }

    /// 是否应该展示“空降高能点”按钮（存在高能点且当前时间在它之前至少 2 秒）。
    func activeHighlight(at currentTime: Double, enabled: Bool = SponsorBlock.enabled) -> SponsorBlock.Highlight? {
        guard enabled, let highlight, currentTime < highlight.time - 2 else { return nil }
        return highlight
    }
}

/// B 站空降数据加载与回退协调状态（纯值类型，便于单元测试）：
/// 远程 Re:BilibiliSponsorBlock 优先；仅当远程返回空数据或不可达时允许本地弹幕/评论回退，
/// 且所有更新保留 `SponsorSkipEngine` 已跳过记录，避免迟到的弹幕/评论覆盖远程数据或重复触发跳过。
struct BiliSponsorSessionState: Sendable, Equatable {
    private(set) var remoteResolved = false
    private(set) var hasRemoteData = false
    var engine = SponsorSkipEngine()

    mutating func reset() {
        remoteResolved = false
        hasRemoteData = false
        engine.reset()
    }

    /// 应用远程 Re:BilibiliSponsorBlock 查询结果；返回是否命中非空远程数据。
    @discardableResult
    mutating func applyRemote(_ data: SponsorBlock.VideoData?) -> Bool {
        remoteResolved = true
        if let data, !data.isEmpty {
            hasRemoteData = true
            engine.update(with: data)
            return true
        }
        hasRemoteData = false
        return false
    }

    /// 仅当远程查询已完成且未命中任何片段/高能点时，才应用本地弹幕/评论识别结果。
    @discardableResult
    mutating func applyLocalFallback(_ data: SponsorBlock.VideoData) -> Bool {
        guard remoteResolved, !hasRemoteData else { return false }
        engine.update(with: data)
        return true
    }
}
