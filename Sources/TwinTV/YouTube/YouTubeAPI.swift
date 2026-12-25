import CryptoKit
import Foundation

/// 一个 YouTube 视频卡片的数据。
struct YouTubeVideo: Sendable, Hashable {
    var id = ""
    var title = ""
    var channel = ""
    var channelID = ""
    var thumbnail = ""
    var duration = ""
    var views = ""
    var published = ""
    var isLive = false
}

/// 一页结果与下一页的 continuation token。
struct YouTubePage: Sendable {
    var videos: [YouTubeVideo]
    var continuation: String?
    /// YouTube 没给内容时的提示（例如账号关闭了观看记录时首页的 feedNudge）。
    var notice: String?
}

/// 播放页信息（`next` 接口）。
struct YouTubeWatchInfo: Sendable {
    var title = ""
    var views = ""
    var date = ""
    var channel = ""
    var channelID = ""
    var channelAvatar = ""
    var subscribers = ""
    var description = ""
    var related: [YouTubeVideo] = []
    /// 正在直播（观看数显示为“正在观看”）。
    var isLive = false
    /// 点赞数（按钮上的文字，例如“1.2万”）。
    var likes = ""
    /// 当前登录账号是否已点赞 / 已订阅该频道。
    var isLiked = false
    var isSubscribed = false
    /// 评论区第一页的 continuation（为空表示评论关闭）。
    var commentsToken: String?
    /// 章节（简介里的时间轴或 YouTube 自动章节）。
    var chapters: [YouTubeChapter] = []
    /// 高频播放曲线（YouTube 官方 Most Replayed / heatMarkerRenderer，0…1 归一化）。
    var mostReplayed: [Double] = []
    /// 直播聊天第一页的 continuation（只有直播且聊天开启时有）。
    var liveChatToken: String?
    /// 直播关闭了聊天时 YouTube 给的提示（例如“此直播停用了聊天功能。”）。
    var liveChatNotice = ""
}

struct YouTubeChapter: Sendable, Hashable {
    var start: Int
    var title: String
    var thumbnail: String
}

/// 频道主页头部信息（`browse` 频道页接口）。
struct YouTubeChannelInfo: Sendable, Equatable {
    var id: String
    var name = ""
    var avatar = ""
    var banner = ""
    var handle = ""
    var subscribers = ""
    var videoCount = ""
    var description = ""
    var isSubscribed = false
}

/// 频道播单卡片数据（2026 `lockupViewModel` 与旧版 `gridPlaylistRenderer` / `playlistRenderer`）。
struct YouTubePlaylist: Sendable, Identifiable, Hashable {
    var id: String
    var title = ""
    var cover = ""
    var videoCountText = ""
    var updatedText = ""
    var channelName = ""
}

/// 一页频道播单与下一页 continuation token。
struct YouTubePlaylistPage: Sendable {
    var items: [YouTubePlaylist]
    var continuation: String?
}

/// 直播聊天一批：消息与下一次拉取的 continuation、建议等待时间。
struct YouTubeLiveChatBatch: Sendable {
    var messages: [LiveDanmakuMessage]
    var next: String?
    var timeoutMs: Int
}

/// 一条评论（`next` 接口评论区返回的 commentEntityPayload）。
struct YouTubeComment: Sendable, Identifiable, Hashable {
    var id: String
    var author: String
    var avatar: String
    var text: String
    var published: String
    var likes: String
    var replies: String
}

/// YouTube 网页版接口（Innertube，youtube.com 自己用的 `/youtubei/v1/*`）。
///
/// 只读取浏览数据：首页、搜索、订阅、历史、相关视频、频道投稿。播放不走这里——
/// YouTube 对非浏览器的播放请求要求浏览器证明（PO Token），伪造客户端身份去绕过属于规避反爬，不做；
/// 播放交给 YouTube 官方的嵌入式播放器（见 `YouTubeEmbedView`）。
///
/// 登录后用用户自己的会话 Cookie 与标准的 `SAPISIDHASH` 授权头请求，与网页版相同。
enum YouTubeAPI {
    static let base = "https://www.youtube.com/youtubei/v1/"
    /// 网页客户端版本号。YouTube 接受较旧的版本号；过旧时接口会报错，改这里即可。
    static let clientVersion = "2.20261222.00.00"
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static var context: [String: Any] {
        let lang = Locale.preferredLanguages.first ?? "zh-CN"
        return ["client": ["clientName": "WEB", "clientVersion": clientVersion, "hl": lang, "gl": "US"]]
    }

    static func post(_ endpoint: String, _ body: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: base + endpoint + "?prettyPrint=false") else { throw BiliError(message: "bad url", code: -1) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "X-Origin")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-Youtube-Client-Version")
        request.timeoutInterval = 15
        var payload = body
        payload["context"] = context
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.httpShouldHandleCookies = false
        let auth = await YouTubeAccount.shared.authorization()
        if let auth {
            request.setValue(auth.cookie, forHTTPHeaderField: "Cookie")
            request.setValue(auth.header, forHTTPHeaderField: "Authorization")
            // 浏览器里第一个（通常唯一）登录的 Google 账号是 0；写 1 会请求“第二个账号”，返回近乎未登录的空页面。
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        }
        let (data, response) = try await NetClient.response(request)
        guard response.statusCode == 200,
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            if response.statusCode == 403, auth == nil {
                throw BiliError(message: "YouTube 暂时限制了该接口请求（403），登录后通常可恢复正常", code: 403)
            }
            throw BiliError(message: "YouTube 请求失败（\(response.statusCode)）", code: response.statusCode)
        }
        if auth != nil {
            // 会话 Cookie 轮换：把响应里更新的值记下来。
            if let fields = response.allHeaderFields as? [String: String] {
                let fresh = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                if !fresh.isEmpty {
                    let map = Dictionary(fresh.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
                    await YouTubeAccount.shared.rotate(map)
                }
            }
            if loggedIn(json) == false { await YouTubeAccount.shared.markExpired() }
        }
        return json
    }

    /// responseContext 里的 logged_in（"1" / "0"）；没有这项时为 nil。
    static func loggedIn(_ json: [String: Any]) -> Bool? {
        let params = (json["responseContext"] as? [String: Any])?["serviceTrackingParams"] as? [[String: Any]] ?? []
        for service in params {
            for p in service["params"] as? [[String: Any]] ?? [] where p["key"] as? String == "logged_in" {
                return (p["value"] as? String) == "1"
            }
        }
        return nil
    }

    // MARK: - 列表

    /// 搜索筛选（YouTube 网页搜索的“筛选条件”，params 为其编码值）。
    enum SearchFilter: String, CaseIterable, Hashable, Sendable {
        case relevance, uploadDate, viewCount, live

        var title: String {
            switch self {
            case .relevance: "相关性"
            case .uploadDate: "最新上传"
            case .viewCount: "最多观看"
            case .live: "只看直播"
            }
        }

        var params: String? {
            switch self {
            case .relevance: nil
            case .uploadDate: "CAI="
            case .viewCount: "CAM="
            case .live: "EgJAAQ=="
            }
        }
    }

    static func search(_ query: String, filter: SearchFilter = .relevance, continuation: String? = nil) async throws
        -> YouTubePage
    {
        var body: [String: Any] = continuation.map { ["continuation": $0] } ?? ["query": query]
        if continuation == nil, let params = filter.params { body["params"] = params }
        let json = try await post("search", body)
        return parsePage(json)
    }

    /// browseId：FEwhat_to_watch 首页，FEsubscriptions 订阅，FEhistory 历史，UC… 频道（params 指定“视频”标签）。
    static func browse(_ browseID: String, params: String? = nil, continuation: String? = nil) async throws -> YouTubePage {
        var body: [String: Any] = continuation.map { ["continuation": $0] } ?? ["browseId": browseID]
        if continuation == nil, let params { body["params"] = params }
        return parsePage(try await post("browse", body))
    }

    /// 频道主页头部信息（头像、名称、订阅数、简介、当前订阅状态）。
    static func channelInfo(_ channelID: String) async throws -> YouTubeChannelInfo {
        let json = try await post("browse", ["browseId": channelID, "params": channelVideosParams])
        return parseChannelInfo(json, channelID: channelID)
    }

    static func parseChannelInfo(_ json: [String: Any], channelID: String) -> YouTubeChannelInfo {
        var info = YouTubeChannelInfo(id: channelID)
        if let meta = first("channelMetadataRenderer", in: json) {
            if info.name.isEmpty { info.name = meta["title"] as? String ?? "" }
            let metaDesc = meta["description"] as? String ?? ""
            if !metaDesc.isEmpty { info.description = metaDesc }
            if info.avatar.isEmpty { info.avatar = thumbnail(meta["avatar"]) }
        }
        if let header = first("c4TabbedHeaderRenderer", in: json) {
            if info.name.isEmpty { info.name = text(header["title"]) }
            if info.avatar.isEmpty { info.avatar = thumbnail(header["avatar"]) }
            info.banner = thumbnail(header["banner"])
            info.handle = text(header["channelHandleText"])
            info.subscribers = text(header["subscriberCountText"])
            info.videoCount = text(header["videosCountText"])
        }
        if let header = first("pageHeaderViewModel", in: json) {
            if info.name.isEmpty {
                info.name = text((header["title"] as? [String: Any])?["dynamicTextViewModel"].flatMap { ($0 as? [String: Any])?["text"] })
            }
            if info.avatar.isEmpty, let image = header["image"] {
                info.avatar = bestImageURL(in: image)
            }
            if info.banner.isEmpty, let banner = header["banner"] {
                info.banner = bestImageURL(in: banner)
            }
            if let desc = header["description"] {
                var headerDesc = text(desc)
                if headerDesc.isEmpty {
                    walk(desc) { k, v in
                        if headerDesc.isEmpty, k == "descriptionPreviewViewModel" {
                            headerDesc = text(v["description"])
                        }
                    }
                }
                if headerDesc.count > info.description.count {
                    info.description = headerDesc
                }
            }
            if let meta = header["metadata"] {
                walk(meta) { k, v in
                    guard k == "contentMetadataViewModel" else { return }
                    for row in v["metadataRows"] as? [[String: Any]] ?? [] {
                        for part in row["metadataParts"] as? [[String: Any]] ?? [] {
                            let s = text(part["text"])
                            if info.handle.isEmpty, s.hasPrefix("@") {
                                info.handle = s
                            } else if info.subscribers.isEmpty, s.contains("订阅") || s.lowercased().contains("subscriber") {
                                info.subscribers = s
                            } else if info.videoCount.isEmpty, s.contains("视频") || s.contains("影片") || s.lowercased().contains("video") {
                                info.videoCount = s
                            }
                        }
                    }
                }
            }
        }
        if let subRenderer = first("subscribeButtonRenderer", in: json),
            let subscribed = subRenderer["subscribed"] as? Bool
        {
            info.isSubscribed = subscribed
        } else if let subVM = first("subscribeButtonViewModel", in: json),
            let subscribed = subVM["isSubscribed"] as? Bool
        {
            info.isSubscribed = subscribed
        }
        return info
    }

    static func watchInfo(_ videoID: String) async throws -> YouTubeWatchInfo {
        do {
            let json = try await post("next", ["videoId": videoID])
            return parseWatchInfo(json, videoID: videoID)
        } catch {
            if error is CancellationError { throw error }
            // 部分网络环境下未登录直调 /youtubei/v1/next 会被返回 403，回退读取网页版 watch 页内嵌的 ytInitialData。
            if let fallback = try? await fetchWatchInitialData(videoID) {
                return parseWatchInfo(fallback, videoID: videoID)
            }
            throw error
        }
    }

    /// 从 `https://www.youtube.com/watch?v=<id>` 页面提取 `ytInitialData` JSON（与 `next` 接口结构一致）。
    static func fetchWatchInitialData(_ videoID: String) async throws -> [String: Any] {
        guard isValidVideoID(videoID),
              let url = URL(string: "https://www.youtube.com/watch?v=\(videoID)")
        else {
            throw BiliError(message: "无效的 YouTube 视频编号", code: -1)
        }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let lang = Locale.preferredLanguages.first ?? "zh-CN"
        request.setValue("\(lang),zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 15
        request.httpShouldHandleCookies = false
        if let auth = await YouTubeAccount.shared.authorization() {
            request.setValue(auth.cookie, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await NetClient.response(request)
        guard response.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let json = extractJSONObject(from: html, after: "var ytInitialData =")
                  ?? extractJSONObject(from: html, after: "window[\"ytInitialData\"] =")
        else {
            throw BiliError(message: "YouTube 播放页加载失败（\(response.statusCode)）", code: response.statusCode)
        }
        return json
    }

    /// 从 HTML / JS 源码中在指定标记之后提取第一个完整平衡的 JSON 对象。
    static func extractJSONObject(from text: String, after marker: String) -> [String: Any]? {
        guard let markerRange = text.range(of: marker),
              let openBrace = text[markerRange.upperBound...].firstIndex(of: "{")
        else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = openBrace
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        let slice = text[openBrace...idx]
                        if let data = slice.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                        {
                            return obj
                        }
                        return nil
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    static func parseWatchInfo(_ json: [String: Any], videoID: String) -> YouTubeWatchInfo {
        var info = YouTubeWatchInfo()
        if let primary = first("videoPrimaryInfoRenderer", in: json) {
            info.title = text(primary["title"])
            info.views = text((primary["viewCount"] as? [String: Any])?["videoViewCountRenderer"].flatMap { ($0 as? [String: Any])?["viewCount"] })
            info.date = text(primary["dateText"])
            let viewCount = (primary["viewCount"] as? [String: Any])?["videoViewCountRenderer"] as? [String: Any]
            info.isLive = viewCount?["isLive"] as? Bool ?? false
        }
        if let secondary = first("videoSecondaryInfoRenderer", in: json) {
            if let owner = (secondary["owner"] as? [String: Any])?["videoOwnerRenderer"] as? [String: Any] {
                info.channel = text(owner["title"])
                info.subscribers = text(owner["subscriberCountText"])
                info.channelAvatar = thumbnail(owner["thumbnail"])
                info.channelID = browseID(owner["navigationEndpoint"])
                // 联合创作（多个频道）：标题在 attributedTitle，头像在 avatarStack，频道列表在点开的对话框里。
                if info.channel.isEmpty { info.channel = text(owner["attributedTitle"]) }
                if info.channelAvatar.isEmpty, let stack = owner["avatarStack"] {
                    info.channelAvatar = firstImageURL(in: stack)
                }
                if info.channelID.isEmpty {
                    walk(owner) { key, value in
                        if info.channelID.isEmpty, key == "browseEndpoint", let id = value["browseId"] as? String { info.channelID = id }
                    }
                }
                if info.subscribers.isEmpty {
                    walk(owner) { key, value in
                        guard info.subscribers.isEmpty, key == "listItemViewModel" else { return }
                        let sub = text(value["subtitle"])
                        if let dot = sub.range(of: "•") { info.subscribers = sub[dot.upperBound...].trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\u{2068}\u{2069}\u{200E}"))) }
                    }
                }
            }
            if let subRenderer = first("subscribeButtonRenderer", in: secondary),
                let subscribed = subRenderer["subscribed"] as? Bool
            {
                info.isSubscribed = subscribed
            } else if let subVM = first("subscribeButtonViewModel", in: secondary),
                let subscribed = subVM["isSubscribed"] as? Bool
            {
                info.isSubscribed = subscribed
            }
            info.description = text(secondary["attributedDescription"]).isEmpty
                ? text(secondary["description"]) : text(secondary["attributedDescription"])
        }
        info.related = parsePage(json).videos.filter { $0.id != videoID }
        // 点赞数与已赞状态：likeButtonViewModel 里默认状态按钮的标题 + likeStatusEntity / isToggled。
        if let like = first("likeButtonViewModel", in: json) {
            walk(like) { key, value in
                if info.likes.isEmpty, key == "buttonViewModel", let t = value["title"] as? String, !t.isEmpty {
                    info.likes = t
                }
                if key == "likeStatusEntity", (value["likeStatus"] as? String) == "LIKE" {
                    info.isLiked = true
                }
                if key == "toggleButtonViewModel", (value["isToggled"] as? Bool) == true {
                    info.isLiked = true
                }
            }
        }
        if !info.isLiked, let entity = first("likeStatusEntity", in: json), (entity["likeStatus"] as? String) == "LIKE" {
            info.isLiked = true
        }
        // 章节：互动面板里的 macroMarkersListItemRenderer（作者章节优先，其次自动章节），按起点去重。
        var seen = Set<Int>()
        walk(json) { key, value in
            guard key == "macroMarkersListItemRenderer",
                let start = ((value["onTap"] as? [String: Any])?["watchEndpoint"] as? [String: Any])?["startTimeSeconds"] as? Int,
                !seen.contains(start)
            else { return }
            seen.insert(start)
            info.chapters.append(YouTubeChapter(start: start, title: text(value["title"]), thumbnail: thumbnail(value["thumbnail"])))
        }
        info.chapters.sort { $0.start < $1.start }
        if info.chapters.count < 2 { info.chapters = [] }
        // 高频播放曲线（Most Replayed）：从 playerOverlays / decoratedPlayerBarRenderer 中提取 heatMarkerRenderer。
        var heatPoints: [(startMs: Double, score: Double)] = []
        walk(json) { key, value in
            guard key == "heatMarkerRenderer" else { return }
            let startMs = (value["timeRangeStartMillis"] as? NSNumber)?.doubleValue
                ?? Double(value["timeRangeStartMillis"] as? String ?? "")
            let score = (value["heatMarkerIntensityScoreNormalized"] as? NSNumber)?.doubleValue
                ?? (value["intensityScoreNormalized"] as? NSNumber)?.doubleValue
            if let startMs, let score, score.isFinite {
                heatPoints.append((startMs, max(0, min(1, score))))
            }
        }
        if heatPoints.count >= 5 {
            heatPoints.sort { $0.startMs < $1.startMs }
            let peak = max(heatPoints.map(\.score).max() ?? 1, 0.0001)
            info.mostReplayed = heatPoints.map { $0.score / peak }
        }
        // 直播聊天：conversationBar.liveChatRenderer（回放聊天不处理）。
        if let chat = first("liveChatRenderer", in: json), (chat["isReplay"] as? Bool) != true {
            walk(chat) { key, value in
                if info.liveChatToken == nil, key == "reloadContinuationData", let token = value["continuation"] as? String {
                    info.liveChatToken = token
                }
            }
        }
        if info.liveChatToken == nil, let bar = first("conversationBarRenderer", in: json),
            let message = first("messageRenderer", in: bar)
        {
            info.liveChatNotice = text(message["text"])
        }
        // 评论区：评论分区（comment-item-section）里的 continuation。
        walk(json) { key, value in
            guard info.commentsToken == nil, key == "itemSectionRenderer",
                (value["sectionIdentifier"] as? String) == "comment-item-section"
            else { return }
            walk(value) { k, v in
                if info.commentsToken == nil, k == "continuationCommand", let token = v["token"] as? String { info.commentsToken = token }
            }
        }
        return info
    }

    // MARK: - 互动（应用内直调 Innertube 接口，不跳转浏览器）

    /// 点赞 / 取消点赞（需要已登录 YouTube 账号）。
    static func setLike(videoID: String, like: Bool) async throws {
        guard await YouTubeAccount.shared.authorization() != nil else {
            throw BiliError(message: "请先在设置里登录 YouTube 账号", code: -1)
        }
        _ = try await post(like ? "like/like" : "like/removelike", ["target": ["videoId": videoID]])
    }

    /// 订阅 / 取消订阅频道（需要已登录 YouTube 账号）。
    static func setSubscribed(channelID: String, subscribe: Bool) async throws {
        guard !channelID.isEmpty else { throw BiliError(message: "缺少频道编号", code: -1) }
        guard await YouTubeAccount.shared.authorization() != nil else {
            throw BiliError(message: "请先在设置里登录 YouTube 账号", code: -1)
        }
        _ = try await post(subscribe ? "subscription/subscribe" : "subscription/unsubscribe", ["channelIds": [channelID]])
    }

    /// 从任意 YouTube 视频链接中提取 11 位视频 ID（支持 watch?v=、youtu.be/、/shorts/、/embed/、/live/）。
    static func extractVideoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let candidate: String?
        if host == "youtu.be" || host == "www.youtu.be" {
            candidate = url.pathComponents.dropFirst().first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com")
            || host == "youtube-nocookie.com" || host.hasSuffix(".youtube-nocookie.com")
        {
            let parts = url.pathComponents.dropFirst()
            if parts.first == "watch" {
                candidate = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "v" })?.value
            } else if let first = parts.first, ["shorts", "embed", "live", "v"].contains(first) {
                candidate = parts.dropFirst().first
            } else {
                candidate = nil
            }
        } else {
            candidate = nil
        }
        guard let id = candidate, isValidVideoID(id) else { return nil }
        return id
    }

    static func isValidVideoID(_ id: String) -> Bool {
        id.count == 11 && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }

    /// 直播聊天（网页版 live_chat/get_live_chat，与 youtube.com 聊天框相同的接口）。
    static func liveChat(continuation: String) async throws -> YouTubeLiveChatBatch {
        let json = try await post("live_chat/get_live_chat", ["continuation": continuation])
        let root = first("liveChatContinuation", in: json) ?? [:]
        var batch = YouTubeLiveChatBatch(messages: [], next: nil, timeoutMs: 5000)
        for c in root["continuations"] as? [[String: Any]] ?? [] {
            for (_, v) in c {
                guard let d = v as? [String: Any], let token = d["continuation"] as? String else { continue }
                batch.next = token
                if let t = d["timeoutMs"] as? Int { batch.timeoutMs = t }
            }
        }
        for action in root["actions"] as? [[String: Any]] ?? [] {
            guard let item = ((action["addChatItemAction"] as? [String: Any])?["item"]) as? [String: Any] else { continue }
            if let r = item["liveChatTextMessageRenderer"] as? [String: Any] {
                batch.messages.append(chatMessage(r, text: chatText(r["message"])))
            } else if let r = item["liveChatPaidMessageRenderer"] as? [String: Any] {
                var m = chatMessage(r, text: chatText(r["message"]))
                m.badge = text(r["purchaseAmountText"])
                m.badgeColor = (r["headerBackgroundColor"] as? Int) ?? 0xFFE62117
                batch.messages.append(m)
            } else if let r = item["liveChatMembershipItemRenderer"] as? [String: Any] {
                var m = chatMessage(r, text: [text(r["headerSubtext"]), chatText(r["message"])].filter { !$0.isEmpty }.joined(separator: " "))
                m.badge = "新会员"
                m.badgeColor = 0xFF0F9D58
                batch.messages.append(m)
            }
        }
        return batch
    }

    private static func chatMessage(_ r: [String: Any], text body: String) -> LiveDanmakuMessage {
        var badge = ""
        for b in r["authorBadges"] as? [[String: Any]] ?? [] {
            let tip = ((b["liveChatAuthorBadgeRenderer"] as? [String: Any])?["tooltip"] as? String) ?? ""
            let icon = (((b["liveChatAuthorBadgeRenderer"] as? [String: Any])?["icon"] as? [String: Any])?["iconType"] as? String) ?? ""
            if icon == "OWNER" { badge = "主播" } else if icon == "MODERATOR" { badge = "管理员" }
            else if badge.isEmpty, !tip.isEmpty, icon.isEmpty { badge = "会员" }
        }
        var m = LiveDanmakuMessage(
            user: text(r["authorName"]), text: body, color: 0xFFFFFF, guardLevel: 0, face: thumbnail(r["authorPhoto"]))
        m.badge = badge
        m.badgeColor = badge == "主播" ? 0xFFE62117 : badge == "管理员" ? 0xFF5E84F1 : badge == "会员" ? 0xFF2BA640 : 0
        return m
    }

    /// 聊天消息的 runs：文字原样，表情取 Unicode（emojiId 本身）或第一个快捷码（:smile:）。
    private static func chatText(_ node: Any?) -> String {
        guard let runs = (node as? [String: Any])?["runs"] as? [[String: Any]] else { return text(node) }
        return runs.map { run in
            if let t = run["text"] as? String { return t }
            if let emoji = run["emoji"] as? [String: Any] {
                if (emoji["isCustomEmoji"] as? Bool) == true {
                    return (emoji["shortcuts"] as? [String])?.first ?? ""
                }
                return emoji["emojiId"] as? String ?? ""
            }
            return ""
        }.joined()
    }

    /// 评论一页：返回评论与下一页 continuation。
    static func comments(continuation: String) async throws -> (comments: [YouTubeComment], next: String?, count: String) {
        let json = try await post("next", ["continuation": continuation])
        var comments: [YouTubeComment] = []
        var seen = Set<String>()
        var next: String?
        var count = ""
        walk(json) { key, value in
            switch key {
            case "commentEntityPayload":
                let props = value["properties"] as? [String: Any] ?? [:]
                let author = value["author"] as? [String: Any] ?? [:]
                let toolbar = value["toolbar"] as? [String: Any] ?? [:]
                let id = props["commentId"] as? String ?? UUID().uuidString
                guard seen.insert(id).inserted else { return }
                comments.append(YouTubeComment(
                    id: id,
                    author: author["displayName"] as? String ?? "",
                    avatar: author["avatarThumbnailUrl"] as? String ?? "",
                    text: ((props["content"] as? [String: Any])?["content"] as? String) ?? "",
                    published: props["publishedTime"] as? String ?? "",
                    likes: toolbar["likeCountNotliked"] as? String ?? "",
                    replies: toolbar["replyCount"] as? String ?? ""))
            case "continuationItemRenderer":
                if let token = ((value["continuationEndpoint"] as? [String: Any])?["continuationCommand"] as? [String: Any])?["token"] as? String {
                    next = token
                }
            case "commentsHeaderRenderer":
                if count.isEmpty {
                    let t = text(value["countText"])
                    if t.rangeOfCharacter(from: .decimalDigits) != nil { count = t }
                }
            default: break
            }
        }
        return (comments, next, count)
    }

    /// 频道的“视频”页（最新上传）。
    static let channelVideosParams = "EgZ2aWRlb3PyBgQKAjoA"
    /// 频道的“播放列表”页（Playlists tab）。
    static let channelPlaylistsParams = "EglwbGF5bGlzdHPyBgQKAkIA"

    /// 频道播单列表（支持 continuation 翻页）。
    static func channelPlaylists(_ channelID: String, continuation: String? = nil) async throws -> YouTubePlaylistPage {
        let body: [String: Any] = continuation.map { ["continuation": $0] }
            ?? ["browseId": channelID, "params": channelPlaylistsParams]
        return parsePlaylistsPage(try await post("browse", body))
    }

    /// 播单内的视频列表（`browseId: "VL" + playlistID`，支持 continuation 翻页）。
    static func playlistVideos(_ playlistID: String, continuation: String? = nil) async throws -> YouTubePage {
        let browseID = playlistID.hasPrefix("VL") ? playlistID : "VL" + playlistID
        let body: [String: Any] = continuation.map { ["continuation": $0] } ?? ["browseId": browseID]
        return parsePage(try await post("browse", body))
    }

    // MARK: - 解析（两种卡片格式：旧的 videoRenderer 与新的 lockupViewModel）

    static func parsePage(_ json: [String: Any]) -> YouTubePage {
        var videos: [YouTubeVideo] = []
        var continuation: String?
        var seen = Set<String>()
        walk(json) { key, value in
            switch key {
            case "videoRenderer", "gridVideoRenderer", "compactVideoRenderer":
                if let v = parseVideoRenderer(value), seen.insert(v.id).inserted { videos.append(v) }
            case "playlistVideoRenderer":
                if let v = parsePlaylistVideoRenderer(value), seen.insert(v.id).inserted { videos.append(v) }
            case "lockupViewModel":
                if let v = parseLockup(value), seen.insert(v.id).inserted { videos.append(v) }
            default: break
            }
        }
        // 只从内容区 / 翻页响应提取 continuationItemRenderer 的分页 token，跳过 header（筛选 chipBar、频道简介弹窗等）。
        continuation = extractFeedContinuation(in: json)
        var notice: String?
        if videos.isEmpty, let nudge = first("feedNudgeRenderer", in: json) {
            let parts = [text(nudge["title"]), text(nudge["subtitle"])].filter { !$0.isEmpty }
            notice = parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        return YouTubePage(videos: videos, continuation: continuation, notice: notice)
    }

    /// 解析频道播单列表页（兼容 2026 `lockupViewModel` 与旧版 `gridPlaylistRenderer` / `playlistRenderer`）。
    static func parsePlaylistsPage(_ json: [String: Any]) -> YouTubePlaylistPage {
        var items: [YouTubePlaylist] = []
        var seen = Set<String>()
        walk(json) { key, value in
            switch key {
            case "lockupViewModel":
                if let p = parsePlaylistLockup(value), seen.insert(p.id).inserted { items.append(p) }
            case "gridPlaylistRenderer", "playlistRenderer":
                if let p = parseLegacyPlaylistRenderer(value), seen.insert(p.id).inserted { items.append(p) }
            default: break
            }
        }
        return YouTubePlaylistPage(items: items, continuation: extractFeedContinuation(in: json))
    }

    private static let playlistLockupTypes: Set<String> = [
        "LOCKUP_CONTENT_TYPE_PLAYLIST",
        "LOCKUP_CONTENT_TYPE_SHOW",
        "LOCKUP_CONTENT_TYPE_PODCAST",
    ]

    private static let ignoredPlaylistMetaLabels: Set<String> = [
        "查看完整播放列表", "view full playlist", "播放列表", "playlist",
    ]

    private static func parsePlaylistLockup(_ r: [String: Any]) -> YouTubePlaylist? {
        let contentType = (r["contentType"] as? String) ?? ""
        let explicitPlaylistID = r["playlistId"] as? String
        guard playlistLockupTypes.contains(contentType) || explicitPlaylistID != nil else {
            return nil
        }
        let id = explicitPlaylistID ?? (r["contentId"] as? String) ?? ""
        guard !id.isEmpty else { return nil }

        let meta = ((r["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]) ?? [:]
        let title = text(meta["title"])
        let cover = bestImageURL(in: r["contentImage"] ?? [:])

        var videoCountText = ""
        walk(r["contentImage"] ?? [:]) { key, value in
            if videoCountText.isEmpty, key == "thumbnailBadgeViewModel" {
                let badge = text(value["text"])
                if !badge.isEmpty { videoCountText = badge }
            }
        }

        var updatedText = ""
        var channelName = ""
        walk(meta["metadata"] ?? [:]) { key, value in
            guard key == "metadataRows", let rows = value["__array"] as? [[String: Any]] else { return }
            for row in rows {
                for part in row["metadataParts"] as? [[String: Any]] ?? [] {
                    let raw = text(part["text"]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !raw.isEmpty else { continue }
                    let lower = raw.lowercased()
                    if ignoredPlaylistMetaLabels.contains(lower) { continue }
                    if lower.contains("更新") || lower.contains("updated") || lower.contains("ago") || lower.hasSuffix("前") {
                        if updatedText.isEmpty { updatedText = raw }
                    } else if channelName.isEmpty {
                        channelName = raw
                    } else if updatedText.isEmpty {
                        updatedText = raw
                    }
                }
            }
        }

        return YouTubePlaylist(
            id: id,
            title: title,
            cover: cover,
            videoCountText: videoCountText,
            updatedText: updatedText,
            channelName: channelName
        )
    }

    private static func parseLegacyPlaylistRenderer(_ r: [String: Any]) -> YouTubePlaylist? {
        guard let id = r["playlistId"] as? String, !id.isEmpty else { return nil }
        let title = text(r["title"])
        var cover = thumbnail(r["thumbnail"])
        if cover.isEmpty, let thumbs = r["thumbnails"] as? [[String: Any]], let firstThumb = thumbs.first {
            cover = thumbnail(firstThumb)
        }
        var countText = text(r["videoCountShortText"])
        if countText.isEmpty { countText = text(r["videoCountText"]) }
        if countText.isEmpty, let rawCount = r["videoCount"] as? String, !rawCount.isEmpty {
            countText = "\(rawCount) 个视频"
        }
        let updatedText = text(r["publishedTimeText"])
        let channelName = text(r["shortBylineText"]).isEmpty ? text(r["longBylineText"]) : text(r["shortBylineText"])
        return YouTubePlaylist(
            id: id,
            title: title,
            cover: cover,
            videoCountText: countText,
            updatedText: updatedText,
            channelName: channelName
        )
    }

    private static func parsePlaylistVideoRenderer(_ r: [String: Any]) -> YouTubeVideo? {
        guard let id = r["videoId"] as? String, !id.isEmpty else { return nil }
        var v = YouTubeVideo(id: id)
        v.title = text(r["title"])
        v.channel = text(r["shortBylineText"]).isEmpty ? text(r["longBylineText"]) : text(r["shortBylineText"])
        v.channelID = browseID(
            (r["shortBylineText"] as? [String: Any]).flatMap { (($0["runs"] as? [[String: Any]])?.first)?["navigationEndpoint"] }
        )
        v.thumbnail = thumbnail(r["thumbnail"])
        v.duration = text(r["lengthText"])
        if let runs = (r["videoInfo"] as? [String: Any])?["runs"] as? [[String: Any]] {
            let parts = runs.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "•" && $0 != "·" }
            if let first = parts.first { v.views = first }
            if parts.count > 1 { v.published = parts.dropFirst().joined(separator: " · ") }
        }
        v.isLive = v.duration.isEmpty && (r["badges"] as? [[String: Any]])?.isEmpty == false
        return v
    }

    private static let ignoredContinuationKeys: Set<String> = [
        "header", "topbar", "chipBar", "chipBarViewModel", "chipCloudRenderer",
        "engagementPanel", "engagementPanels", "showEngagementPanelEndpoint",
    ]

    /// 提取列表分页 continuation token（忽略 header 芯片栏与弹窗里的 continuationCommand）。
    static func extractFeedContinuation(in node: Any) -> String? {
        var token: String?
        func scan(_ current: Any) {
            guard token == nil else { return }
            if let dict = current as? [String: Any] {
                if let cont = dict["continuationItemRenderer"] as? [String: Any],
                   let ep = cont["continuationEndpoint"] as? [String: Any],
                   let cmd = ep["continuationCommand"] as? [String: Any],
                   let t = cmd["token"] as? String, !t.isEmpty
                {
                    token = t
                    return
                }
                for (k, v) in dict where !ignoredContinuationKeys.contains(k) {
                    scan(v)
                    if token != nil { return }
                }
            } else if let array = current as? [Any] {
                for item in array {
                    scan(item)
                    if token != nil { return }
                }
            }
        }
        scan(node)
        return token
    }

    private static func parseVideoRenderer(_ r: [String: Any]) -> YouTubeVideo? {
        guard let id = r["videoId"] as? String else { return nil }
        var v = YouTubeVideo(id: id)
        v.title = text(r["title"])
        v.channel = text(r["ownerText"]).isEmpty ? text(r["longBylineText"]) : text(r["ownerText"])
        v.channelID = browseID((r["ownerText"] as? [String: Any]).flatMap { (($0["runs"] as? [[String: Any]])?.first)?["navigationEndpoint"] })
        v.thumbnail = thumbnail(r["thumbnail"])
        v.duration = text(r["lengthText"])
        v.views = text(r["shortViewCountText"]).isEmpty ? text(r["viewCountText"]) : text(r["shortViewCountText"])
        v.published = text(r["publishedTimeText"])
        v.isLive = v.duration.isEmpty && (r["badges"] as? [[String: Any]])?.isEmpty == false
        return v
    }

    private static func parseLockup(_ r: [String: Any]) -> YouTubeVideo? {
        guard (r["contentType"] as? String) == "LOCKUP_CONTENT_TYPE_VIDEO", let id = r["contentId"] as? String else {
            return nil
        }
        var v = YouTubeVideo(id: id)
        let meta = ((r["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]) ?? [:]
        v.title = ((meta["title"] as? [String: Any])?["content"] as? String) ?? ""
        if let image = meta["image"] {
            walk(image) { key, value in
                if v.channelID.isEmpty, key == "browseEndpoint", let cid = value["browseId"] as? String {
                    v.channelID = cid
                }
            }
        }
        // 元数据行：
        // - 首页/相关推荐通常有两行：第一行频道，第二行 [观看次数, 发布时间]；
        // - 频道投稿页只有一行：[观看次数, 发布时间]（没有频道名行）。
        var rowParts: [[String]] = []
        walk(meta["metadata"] ?? [:]) { key, value in
            if key == "metadataRows", let list = value["__array"] as? [[String: Any]] {
                for row in list {
                    let parts = (row["metadataParts"] as? [[String: Any]])?.compactMap {
                        ($0["text"] as? [String: Any])?["content"] as? String
                    }.filter { !$0.isEmpty } ?? []
                    if !parts.isEmpty { rowParts.append(parts) }
                }
            }
        }
        if rowParts.count >= 2 {
            v.channel = rowParts[0].joined(separator: " · ")
            let stats = rowParts[1]
            v.views = stats.first ?? ""
            if stats.count > 1 { v.published = stats.dropFirst().joined(separator: " · ") }
        } else if let only = rowParts.first {
            if only.count >= 2 || meta["image"] == nil {
                v.views = only.first ?? ""
                if only.count > 1 { v.published = only.dropFirst().joined(separator: " · ") }
            } else {
                v.channel = only.first ?? ""
            }
        }
        walk(r["contentImage"] ?? [:]) { key, value in
            if key == "image", v.thumbnail.isEmpty, let sources = value["sources"] as? [[String: Any]] {
                var url = (sources.last?["url"] as? String) ?? ""
                if url.hasPrefix("//") { url = "https:" + url }
                v.thumbnail = url
            }
            if key == "thumbnailBadgeViewModel" {
                let style = (value["badgeStyle"] as? String) ?? ""
                if style.contains("LIVE") {
                    v.isLive = true
                    v.duration = ""
                } else if !v.isLive, v.duration.isEmpty {
                    v.duration = (value["text"] as? String) ?? ""
                }
            }
        }
        return v
    }

    // MARK: - 工具

    /// 深度遍历 JSON，对每个“键 → 字典”调用回调；数组值包成 `["__array": 数组]` 传给回调。
    static func walk(_ node: Any, _ visit: (String, [String: Any]) -> Void) {
        if let dict = node as? [String: Any] {
            for (k, v) in dict {
                if let d = v as? [String: Any] { visit(k, d) }
                if let a = v as? [Any] { visit(k, ["__array": a]) }
                walk(v, visit)
            }
        } else if let array = node as? [Any] {
            for v in array { walk(v, visit) }
        }
    }

    static func first(_ key: String, in node: Any) -> [String: Any]? {
        var found: [String: Any]?
        walk(node) { k, v in if found == nil, k == key { found = v } }
        return found
    }

    /// `{simpleText}`、`{runs:[{text}]}` 或 `{content}` → 字符串。
    /// 节点里第一张图片的地址（avatarStack 等新式结构：sources[].url）。
    static func firstImageURL(in node: Any) -> String {
        var found = ""
        func visit(_ n: Any) {
            guard found.isEmpty else { return }
            if let d = n as? [String: Any] {
                if let url = d["url"] as? String, url.hasPrefix("http") || url.hasPrefix("//") {
                    found = url.hasPrefix("//") ? "https:" + url : url
                    return
                }
                d.values.forEach(visit)
            } else if let a = n as? [Any] {
                a.forEach(visit)
            }
        }
        visit(node)
        return found
    }

    /// 节点里分辨率最高（优先按 `width` 最大，其次按数组末项）的图片地址（用于 banner / avatarStack 的 sources[].url）。
    static func bestImageURL(in node: Any) -> String {
        var bestURL = ""
        var bestWidth = -1
        func visit(_ n: Any) {
            if let d = n as? [String: Any] {
                if let url = d["url"] as? String, url.hasPrefix("http") || url.hasPrefix("//") {
                    let normalized = url.hasPrefix("//") ? "https:" + url : url
                    let w = (d["width"] as? Int) ?? (d["width"] as? NSNumber)?.intValue ?? 0
                    if w >= bestWidth {
                        bestWidth = w
                        bestURL = normalized
                    }
                    return
                }
                for key in d.keys.sorted() {
                    if let val = d[key] { visit(val) }
                }
            } else if let a = n as? [Any] {
                a.forEach(visit)
            }
        }
        visit(node)
        return bestURL
    }

    static func text(_ node: Any?) -> String {
        guard let d = node as? [String: Any] else { return node as? String ?? "" }
        if let s = d["simpleText"] as? String { return s }
        if let s = d["content"] as? String { return s }
        if let runs = d["runs"] as? [[String: Any]] { return runs.compactMap { $0["text"] as? String }.joined() }
        return ""
    }

    static func thumbnail(_ node: Any?) -> String {
        let list = ((node as? [String: Any])?["thumbnails"] as? [[String: Any]]) ?? []
        var url = (list.last?["url"] as? String) ?? ""
        if url.hasPrefix("//") { url = "https:" + url }
        return url
    }

    static func browseID(_ endpoint: Any?) -> String {
        ((endpoint as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String ?? ""
    }
}
