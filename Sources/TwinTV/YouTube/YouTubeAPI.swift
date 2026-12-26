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
    var notice: String?
    var emptyMessage: String?
}

/// 播放页信息。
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
    /// 本机是否已收藏视频 / 已关注该频道。
    var isLiked = false
    var isSubscribed = false
    /// 评论区第一页的 continuation（为空表示评论关闭）。
    var commentsToken: String?
    /// 章节（简介里的时间轴或 YouTube 自动章节）。
    var chapters: [YouTubeChapter] = []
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

/// 频道主页头部信息。
struct YouTubeChannelInfo: Codable, Sendable, Equatable {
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

/// 频道播单卡片数据。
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

/// 一条评论。
struct YouTubeComment: Sendable, Identifiable, Hashable {
    var id: String
    var author: String
    var avatar: String
    var text: String
    var published: String
    var likes: String
    var replies: String
}

/// All browsing goes through public Atom feeds, oEmbed or documented read-only API calls.
enum YouTubeAPI {
    static let base = YouTubeDataClient.base
    static let channelVideosParams = "videos"
    static let homeID = "public-feed"
    static let subscriptionsID = "subscriptions"
    static let localChannelsID = "followed-channels"
    static let likedID = "my-likes"

    enum SearchFilter: String, CaseIterable, Hashable, Sendable {
        case relevance, uploadDate, viewCount, live

        static func available(data: Bool) -> [Self] { data ? allCases : [.uploadDate, .viewCount] }

        var title: String {
            switch self {
            case .relevance: "相关性"
            case .uploadDate: "最新上传"
            case .viewCount: "最多观看"
            case .live: "只看直播"
            }
        }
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

    static func isChannelID(_ id: String) -> Bool {
        id.count == 24 && id.hasPrefix("UC") && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
    }

    static func channelID(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isChannelID(text) { return text }
        guard let link = URL(string: text), link.scheme == "https", let host = link.host,
              host == "youtube.com" || host.hasSuffix(".youtube.com"),
              link.pathComponents.count >= 3, link.pathComponents[1] == "channel" else { return nil }
        let id = link.pathComponents[2]
        return isChannelID(id) ? id : nil
    }

    static func client() async throws -> YouTubeDataClient? {
        try await YouTubeAccount.shared.access().map(YouTubeDataClient.init(access:))
    }

    static func dataRequired() -> BiliError {
        BiliError(message: "此功能需要在设置的「账号」中连接 YouTube Data API，也可以在 YouTube 官网查看。", code: -1)
    }

    static func channelBatch(_ ids: [String], continuation: String?) -> (ids: [String], next: String?) {
        var seen = Set<String>()
        let all = ids.filter { isChannelID($0) && seen.insert($0).inserted }
        let first = min(all.count, max(0, Int(continuation ?? "") ?? 0))
        let end = min(all.count, first + 6)
        return (Array(all[first..<end]), end < all.count ? String(end) : nil)
    }

    static func publicHome(continuation: String? = nil, refresh: Bool = false) async throws -> YouTubePage {
        let followed = await YouTubeLibrary.shared.ids(.channels)
        let batch = channelBatch(YouTubePublicFeed.featured.map(\.id) + followed, continuation: continuation)
        return try await YouTubePublicFeed.shared.recent(batch.ids, refresh: refresh, next: batch.next)
    }

    static func search(_ query: String, filter: SearchFilter = .relevance, continuation: String? = nil,
                       refresh: Bool = false) async throws -> YouTubePage {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: term), let id = extractVideoID(from: url) {
            let item = try await YouTubePublicFeed.oEmbed(id)
            return YouTubePage(videos: [item])
        }
        if let channel = channelID(term) { return try await browse(channel, continuation: continuation, refresh: refresh) }
        guard let client = try await client() else {
            var page = try await publicHome(continuation: continuation, refresh: refresh)
            var matches = page.videos.filter { video in
                term.isEmpty || [video.title, video.channel, video.channelID].contains { $0.localizedCaseInsensitiveContains(term) }
            }
            if filter == .live { matches = matches.filter(\.isLive) }
            if filter == .viewCount { matches.sort { Self.numericCount($0.views) > Self.numericCount($1.views) } }
            page.videos = matches
            page.emptyMessage = "已搜索的频道中没有匹配的视频。可粘贴链接或在 YouTube 搜索全站。"
            return page
        }
        var fields = ["part": "snippet", "q": term, "type": "video", "maxResults": "25", "videoEmbeddable": "true"]
        switch filter {
        case .relevance: break
        case .viewCount: fields["order"] = "viewCount"
        case .uploadDate: fields["order"] = "date"
        case .live: fields["eventType"] = "live"
        }
        let result = try await client.list(.search, fields, page: continuation)
        let ids = result.items.compactMap(\.videoID)
        let videos = try await client.videos(ids)
        return YouTubePage(videos: videos, continuation: result.nextPageToken)
    }

    static func numericCount(_ text: String) -> Double {
        let base = Double(text.prefix { $0.isNumber || $0 == "." }) ?? 0
        return base * (text.contains("亿") ? 100_000_000 : text.contains("万") ? 10_000 : 1)
    }

    static func browse(_ browseID: String, params: String? = nil, continuation: String? = nil, refresh: Bool = false) async throws -> YouTubePage {
        if let kind = YouTubeLibrary.ListKind(rawValue: browseID), kind != .channels {
            return await YouTubeLibrary.shared.records(kind, page: continuation)
        }
        if browseID == localChannelsID {
            let batch = channelBatch(await YouTubeLibrary.shared.ids(.channels), continuation: continuation)
            return try await YouTubePublicFeed.shared.recent(batch.ids, refresh: refresh, next: batch.next)
        }
        if browseID == homeID { return try await publicHome(continuation: continuation, refresh: refresh) }
        if isChannelID(browseID) {
            guard let client = try await client() else {
                let feed = try await YouTubePublicFeed.shared.channel(browseID, refresh: refresh)
                return YouTubePage(videos: feed.videos)
            }
            let result = try await client.list(.channels, ["id": browseID, "part": "contentDetails"])
            guard let uploads = result.items.first?.contentDetails?.relatedPlaylists?.uploads else {
                throw BiliError(message: "该频道暂无公开投稿。", code: 404)
            }
            return try await playlistVideos(uploads, continuation: continuation)
        }
        guard let client = try await client(), client.access.authorized else { throw dataRequired() }
        if browseID == subscriptionsID {
            let result = try await client.list(.subscriptions,
                ["part": "snippet", "mine": "true", "maxResults": "6", "order": "relevance"], page: continuation)
            let ids = result.items.compactMap { $0.snippet?.resourceId?.channelId }
            return try await YouTubePublicFeed.shared.recent(ids, refresh: refresh, next: result.nextPageToken)
        }
        if browseID == likedID {
            let result = try await client.list(.videos,
                ["part": YouTubeDataClient.videoParts, "myRating": "like", "maxResults": "40"], page: continuation)
            return YouTubePage(videos: result.items.compactMap(\.video), continuation: result.nextPageToken)
        }
        throw dataRequired()
    }

    static func charts(category: String?, language: String, continuation: String?) async throws -> YouTubePage {
        guard let client = try await client() else { throw dataRequired() }
        var params = ["part": YouTubeDataClient.videoParts, "chart": "mostPopular", "maxResults": "36",
                      "regionCode": language == "zh" ? "TW" : (language == "ja" ? "JP" : "US")]
        if let category { params["videoCategoryId"] = category }
        let result = try await client.list(.videos, params, page: continuation)
        return YouTubePage(videos: result.items.compactMap(\.video), continuation: result.nextPageToken)
    }

    static let channelInfoCache = ResponseCache(maxEntries: 128)
    static let channelInfoCacheTTL: TimeInterval = 90

    static func channelInfoCacheKey(channelID: String, scope: String) -> String {
        ResponseCache.cacheKey(
            url: base + "channels",
            parameters: [("id", channelID)],
            scope: scope
        )
    }

    static func invalidateChannelInfoCache(channelID: String? = nil) async {
        if let channelID, !channelID.isEmpty {
            let prefix = ResponseCache.cacheKey(
                url: base + "channels",
                parameters: [("id", channelID)]
            )
            await channelInfoCache.invalidate(prefix: prefix)
        } else {
            await channelInfoCache.clear()
        }
    }

    /// 频道主页头部信息（头像、名称、订阅数、简介、当前订阅状态）。默认走 90s 只读内存缓存，刷新时可传 `bypassCache: true`。
    static func channelInfo(_ channelID: String, bypassCache: Bool = false) async throws -> YouTubeChannelInfo {
        let scope = await MainActor.run {
            let acct = YouTubeAccount.shared
            return "\(acct.isLoggedIn ? "auth" : "anon")-\(acct.sessionVersion)"
        }
        let key = channelInfoCacheKey(channelID: channelID, scope: scope)
        if !bypassCache,
            let cached = await channelInfoCache.get(key),
            let decoded = try? JSONDecoder().decode(YouTubeChannelInfo.self, from: cached)
        {
            return decoded
        }
        guard isChannelID(channelID) else { throw BiliError(message: "无效的频道编号。", code: -1) }
        var info: YouTubeChannelInfo
        if let client = try await client() {
            let result = try await client.list(.channels, ["part": "snippet,statistics,brandingSettings", "id": channelID])
            guard let parsed = result.items.first?.channel else {
                throw BiliError(message: "找不到这个频道。", code: 404)
            }
            info = parsed
        } else {
            let publicFeed = try await YouTubePublicFeed.shared.channel(channelID, refresh: bypassCache)
            info = YouTubeChannelInfo(id: channelID, name: publicFeed.name)
        }
        info.isSubscribed = await YouTubeLibrary.shared.contains(channelID, in: .channels)
        if let encoded = try? JSONEncoder().encode(info) {
            await channelInfoCache.set(key, data: encoded, ttl: channelInfoCacheTTL)
        }
        return info
    }

    static func channelPlaylists(_ channelID: String, continuation: String? = nil) async throws -> YouTubePlaylistPage {
        guard let client = try await client() else { throw dataRequired() }
        let result = try await client.list(.playlists,
            ["part": "snippet,contentDetails", "channelId": channelID, "maxResults": "30"], page: continuation)
        return .init(items: result.items.compactMap(\.playlist), continuation: result.nextPageToken)
    }

    static func playlistVideos(_ playlistID: String, continuation: String? = nil) async throws -> YouTubePage {
        guard let client = try await client() else { throw dataRequired() }
        let result = try await client.list(.playlistItems,
            ["part": "contentDetails,status", "playlistId": playlistID, "maxResults": "50"], page: continuation)
        let ids = result.items.filter { $0.status?.privacyStatus != "private" }.compactMap(\.contentDetails?.videoId)
        return .init(videos: try await client.videos(ids), continuation: result.nextPageToken)
    }

    static func watchInfo(_ videoID: String) async throws -> YouTubeWatchInfo {
        guard isValidVideoID(videoID) else { throw BiliError(message: "无效的 YouTube 视频编号", code: -1) }
        var info = YouTubeWatchInfo()
        let video: YouTubeVideo
        if let client = try await client() {
            let result = try await client.list(.videos, ["part": YouTubeDataClient.videoParts, "id": videoID])
            guard let item = result.items.first, let current = item.video else {
                throw BiliError(message: "视频不可用，可能仅允许在 YouTube 播放。", code: 404)
            }
            video = current
            info.description = item.snippet?.description ?? ""
            info.likes = YouTubeDataClient.count(item.statistics?.likeCount)
            info.commentsToken = Cursor(resource: videoID).encoded
            if let chat = item.liveStreamingDetails?.activeLiveChatId {
                info.liveChatToken = Cursor(resource: chat).encoded
            } else if video.isLive { info.liveChatNotice = "当前直播未提供公开聊天。" }
            info.chapters = chapters(from: info.description)
        } else if let cached = await YouTubePublicFeed.shared.lookup(videoID) {
            video = cached
        } else {
            video = try await YouTubePublicFeed.oEmbed(videoID)
        }
        try Task.checkCancellation()
        info.title = video.title
        info.views = video.views
        info.date = video.published
        info.channel = video.channel
        info.channelID = video.channelID
        info.isLive = video.isLive
        info.isLiked = await YouTubeLibrary.shared.contains(videoID, in: .star)
        info.isSubscribed = await YouTubeLibrary.shared.contains(video.channelID, in: .channels)
        return info
    }

    static func chapters(from text: String) -> [YouTubeChapter] {
        var items: [YouTubeChapter] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard words.count == 2 else { continue }
            let parts = words[0].split(separator: ":")
            guard (2...3).contains(parts.count), parts.allSatisfy({ $0.count <= 3 && $0.allSatisfy(\.isNumber) }),
                  parts.dropFirst().allSatisfy({ $0.count == 2 && (Int($0) ?? 60) < 60 }) else { continue }
            let seconds = parts.reduce(0) { $0 * 60 + (Int($1) ?? 0) }
            guard seconds > (items.last?.start ?? -1) else { continue }
            items.append(.init(start: seconds, title: String(words[1]), thumbnail: ""))
        }
        return items
    }

    private struct Cursor: Codable {
        let resource: String
        var token: String?
        var encoded: String? { (try? JSONEncoder().encode(self))?.base64EncodedString() }
        static func decode(_ value: String) throws -> Self {
            guard let data = Data(base64Encoded: value), let cursor = try? JSONDecoder().decode(Self.self, from: data)
            else { throw BiliError(message: "列表已更新，请刷新页面。", code: -1) }
            return cursor
        }
    }

    static func comments(continuation: String) async throws -> (comments: [YouTubeComment], next: String?, count: String) {
        guard let client = try await client() else { throw dataRequired() }
        let cursor = try Cursor.decode(continuation)
        let result = try await client.list(.commentThreads, ["part": "snippet", "textFormat": "plainText",
            "order": "relevance", "maxResults": "40", "videoId": cursor.resource], page: cursor.token)
        let next = result.nextPageToken.flatMap { Cursor(resource: cursor.resource, token: $0).encoded }
        return (result.items.compactMap(\.comment), next, result.pageInfo?.totalResults.map(String.init) ?? "")
    }

    static func liveChat(continuation: String) async throws -> YouTubeLiveChatBatch {
        guard let client = try await client() else { throw dataRequired() }
        let cursor = try Cursor.decode(continuation)
        let result = try await client.list(.liveChat, ["part": "snippet,authorDetails", "liveChatId": cursor.resource,
                                                        "maxResults": "200"], page: cursor.token)
        let next = result.nextPageToken.flatMap { Cursor(resource: cursor.resource, token: $0).encoded }
        return .init(messages: result.items.compactMap(\.chat), next: result.offlineAt == nil ? next : nil,
                     timeoutMs: max(2000, result.pollingIntervalMillis ?? 5000))
    }

    @MainActor static func setLike(videoID: String, like: Bool) async throws {
        guard isValidVideoID(videoID) else { throw BiliError(message: "无法识别此视频。", code: -1) }
        YouTubeLibrary.shared.set(videoID, in: .star, enabled: like)
    }

    @MainActor static func setSubscribed(channelID: String, subscribe: Bool) async throws {
        guard isChannelID(channelID) else { throw BiliError(message: "无法识别此频道，请在 YouTube 打开。", code: -1) }
        YouTubeLibrary.shared.set(channelID, in: .channels, enabled: subscribe)
        await invalidateChannelInfoCache(channelID: channelID)
    }
}
