import Foundation

/// A confined read-only client for documented YouTube Data API v3 resources.
struct YouTubeDataClient: Sendable {
    enum Access: Sendable {
        case key(String), oauth(String)
        var authorized: Bool { if case .oauth = self { return true }; return false }
    }

    enum Endpoint: String, Sendable {
        case videos, search, channels, subscriptions, playlists, playlistItems, commentThreads
        case liveChat = "liveChat/messages"
    }

    struct Page: Decodable, Sendable {
        let items: [Resource]
        let nextPageToken: String?
        let pollingIntervalMillis: Int?
        let offlineAt: String?
        let pageInfo: PageInfo?
        struct PageInfo: Decodable { let totalResults: Int? }
    }

    struct Resource: Decodable, Sendable {
        let id: Identifier?
        let snippet: Snippet?
        let statistics: Statistics?
        let contentDetails: Details?
        let liveStreamingDetails: Live?
        let brandingSettings: Branding?
        let status: Status?
        let authorDetails: Author?

        struct Identifier: Decodable {
            var value: String?
            var videoId: String?
            var channelId: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let string = try? container.decode(String.self) { value = string; return }
                let fields = try container.decode([String: String].self)
                videoId = fields["videoId"]
                channelId = fields["channelId"]
            }
        }

        struct Snippet: Decodable {
            let title, description, publishedAt, channelId, channelTitle, customUrl, liveBroadcastContent: String?
            let thumbnails: [String: Thumbnail]?
            let resourceId: Identifier?
            let topLevelComment: Comment?
            let totalReplyCount: Int?
            let displayMessage: String?
            struct Thumbnail: Decodable { let url: String? }
            var cover: String {
                for name in ["maxres", "standard", "high", "medium", "default"] {
                    if let link = thumbnails?[name]?.url, link.hasPrefix("https://") { return link }
                }
                return ""
            }
        }
        struct Comment: Decodable {
            let id: String?
            let snippet: Body?
            struct Body: Decodable {
                let authorDisplayName, authorProfileImageUrl, textDisplay, publishedAt: String?
                let likeCount: Int?
            }
        }
        struct Statistics: Decodable { let viewCount, likeCount, subscriberCount, videoCount: String? }
        struct Details: Decodable {
            let duration, videoId, videoPublishedAt: String?
            let itemCount: Int?
            let relatedPlaylists: Related?
            struct Related: Decodable { let uploads: String? }
        }
        struct Live: Decodable { let activeLiveChatId, actualStartTime, actualEndTime: String? }
        struct Branding: Decodable {
            let image: Image?
            struct Image: Decodable { let bannerExternalUrl: String? }
        }
        struct Status: Decodable { let privacyStatus, uploadStatus: String?; let embeddable: Bool? }
        struct Author: Decodable {
            let displayName, profileImageUrl: String?
            let isChatOwner, isChatModerator, isChatSponsor: Bool?
        }

        var videoID: String? {
            contentDetails?.videoId ?? snippet?.resourceId?.videoId ?? id?.videoId ?? id?.value
        }

        var video: YouTubeVideo? {
            guard let videoID, YouTubeAPI.isValidVideoID(videoID), let snippet, let title = snippet.title,
                  !title.isEmpty, !["Private video", "Deleted video"].contains(title),
                  status?.privacyStatus != "private", status?.uploadStatus != "deleted" else { return nil }
            let live = snippet.liveBroadcastContent == "live" ||
                (liveStreamingDetails?.actualStartTime != nil && liveStreamingDetails?.actualEndTime == nil)
            let duration = YouTubeDataClient.duration(contentDetails?.duration)
            let date = contentDetails?.videoPublishedAt ?? snippet.publishedAt ?? ""
            return YouTubeVideo(id: videoID, title: title, channel: snippet.channelTitle ?? "",
                                channelID: snippet.channelId ?? "", thumbnail: snippet.cover,
                                duration: duration > 0 ? TwinFormat.sec2Time(duration) : "",
                                views: YouTubeDataClient.count(statistics?.viewCount),
                                published: String(date.prefix(10)), isLive: live)
        }

        var playlist: YouTubePlaylist? {
            guard let id = id?.value, !id.isEmpty, let snippet, let title = snippet.title else { return nil }
            return .init(id: id, title: title, cover: snippet.cover,
                         videoCountText: contentDetails?.itemCount.map { "\($0) 个视频" } ?? "",
                         updatedText: String((snippet.publishedAt ?? "").prefix(10)), channelName: snippet.channelTitle ?? "")
        }

        var channel: YouTubeChannelInfo? {
            guard let id = id?.value, let snippet, let title = snippet.title else { return nil }
            return .init(id: id, name: title, avatar: snippet.cover, banner: brandingSettings?.image?.bannerExternalUrl ?? "",
                         handle: snippet.customUrl ?? "", subscribers: YouTubeDataClient.count(statistics?.subscriberCount),
                         videoCount: YouTubeDataClient.count(statistics?.videoCount), description: snippet.description ?? "")
        }

        var comment: YouTubeComment? {
            guard let item = snippet?.topLevelComment, let id = item.id, let body = item.snippet, let text = body.textDisplay else { return nil }
            return .init(id: id, author: body.authorDisplayName ?? "", avatar: body.authorProfileImageUrl ?? "",
                         text: text, published: String((body.publishedAt ?? "").prefix(10)),
                         likes: body.likeCount.map(String.init) ?? "", replies: snippet?.totalReplyCount.map(String.init) ?? "")
        }

        var chat: LiveDanmakuMessage? {
            guard let body = snippet?.displayMessage, !body.isEmpty else { return nil }
            let author = authorDetails
            var item = LiveDanmakuMessage(user: author?.displayName ?? "", text: body, color: 0xFFFFFF,
                                         guardLevel: 0, face: author?.profileImageUrl ?? "")
            if author?.isChatOwner == true { item.badge = "主播"; item.badgeColor = 0xFFE62117 }
            else if author?.isChatModerator == true { item.badge = "管理员"; item.badgeColor = 0xFF5E84F1 }
            else if author?.isChatSponsor == true { item.badge = "会员"; item.badgeColor = 0xFF2BA640 }
            return item
        }
    }

    private struct ErrorEnvelope: Decodable {
        struct Record: Decodable {
            struct Detail: Decodable { let reason: String? }
            let errors: [Detail]?
        }
        let error: Record?
    }

    let access: Access
    static let base = "https://youtube.googleapis.com/youtube/v3/"
    static let videoParts = "snippet,statistics,contentDetails,liveStreamingDetails,status"
    static func count(_ number: String?) -> String {
        guard let number, let value = Int(number), value >= 0 else { return "" }
        return TwinFormat.num2w(value)
    }

    static func duration(_ value: String?) -> Int {
        guard let value, value.hasPrefix("P"), value.utf8.count < 40 else { return 0 }
        var total = 0
        var n = 0
        for ch in value.dropFirst() {
            if ch == "T" { continue }
            if let digit = ch.wholeNumberValue {
                guard n <= 100000 else { return 0 }
                n = n * 10 + digit
            } else {
                switch ch {
                case "D": total += n * 86400
                case "H": total += n * 3600
                case "M": total += n * 60
                case "S": total += n
                default: return 0
                }
                n = 0
            }
        }
        return total
    }

    func request(_ endpoint: Endpoint, _ parameters: [String: String], page: String? = nil) throws -> URLRequest {
        var parts = URLComponents(string: Self.base + endpoint.rawValue)
        var fields = parameters
        if let page, !page.isEmpty { fields["pageToken"] = page }
        parts?.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch access {
        case .oauth(let token): request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        case .key(let key): request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        }
        return request
    }

    func list(_ endpoint: Endpoint, _ parameters: [String: String], page: String? = nil) async throws -> Page {
        let request = try request(endpoint, parameters, page: page)
        let (data, response) = try await NetClient.response(request, on: NetClient.authenticated)
        try Task.checkCancellation()
        if response.statusCode == 401, case .oauth(let token) = access {
            await YouTubeAccount.shared.markExpired(access: token)
            throw YouTubeOAuth.Failure.expired
        }
        return try Self.decode(data, status: response.statusCode)
    }

    static func decode(_ data: Data, status: Int) throws -> Page {
        guard status == 200 else {
            let reason = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error?.errors?.first?.reason
            let message: String = switch reason {
            case "quotaExceeded", "dailyLimitExceeded": "YouTube 数据配额已用完，稍后再试或在 YouTube 打开。"
            case "commentsDisabled": "视频已关闭评论。"
            case "liveChatEnded", "liveChatDisabled": "直播聊天已结束或已关闭。"
            case "playlistNotFound", "playlistItemsNotAccessible": "播单不可用或尚未公开。"
            case "keyInvalid", "accessNotConfigured", "forbidden": "请检查 YouTube Data API 配置和访问权限。"
            default: status == 429 ? "YouTube 请求过于频繁，请稍后重试。" : "YouTube 数据暂时不可用（\(status)），请检查网络和授权。"
            }
            throw BiliError(message: message, code: status)
        }
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
            throw BiliError(message: "无法读取 YouTube 返回的数据，请稍后重试。", code: -1)
        }
        return page
    }

    static func myChannel(access: String) async throws -> String {
        let page = try await Self(access: .oauth(access)).list(.channels, ["mine": "true", "part": "id"])
        guard let id = page.items.first?.id?.value, YouTubeAPI.isChannelID(id) else { throw YouTubeOAuth.Failure.noChannel }
        return id
    }

    func videos(_ ids: [String]) async throws -> [YouTubeVideo] {
        let ids = Array(ids.filter(YouTubeAPI.isValidVideoID).prefix(50))
        guard !ids.isEmpty else { return [] }
        let page = try await list(.videos, ["part": Self.videoParts, "id": ids.joined(separator: ",")])
        let indexed = Dictionary(page.items.compactMap(\.video).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // videos.list may omit unavailable IDs or return results in a different order.
        return ids.compactMap { indexed[$0] }
    }
}
