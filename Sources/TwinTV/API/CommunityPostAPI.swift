import Foundation

/// 跨平台图文帖子（B 站图文/文字/转发动态 & YouTube 社区帖子）。
struct CommunityPost: Identifiable, Sendable, Hashable {
    struct Quoted: Sendable, Hashable {
        var authorName: String
        var text: String
        var images: [URL]
    }

    enum CommentTarget: Sendable, Hashable {
        case bilibili(oid: UInt64, type: Int)
        case youtube(postID: String, browseID: String?, params: String?)
    }

    var id: String
    var platform: RecPlatform
    var authorName: String
    var authorAvatar: URL?
    /// B 站为 `mid` 字符串，YouTube 为 `channelID`（UC…）。
    var authorID: String
    var pubTimeText: String
    var text: String
    var images: [URL] = []
    var pollChoices: [String] = []
    var videoAttachment: VideoCardItem?
    var quoted: Quoted?
    var likeText: String = ""
    var commentText: String = ""
    var forwardText: String = ""
    var commentTarget: CommentTarget? = nil
}

struct CommunityPostPage: Sendable {
    var items: [CommunityPost]
    var nextCursor: String?
    var hasMore: Bool
}

// MARK: - 哔哩哔哩图文动态接口

extension BiliAPI {
    static let dynamicAllFeed = apiBase + "/x/polymer/web-dynamic/v1/feed/all"
    static let dynamicSpaceFeed = apiBase + "/x/polymer/web-dynamic/v1/feed/space"

    /// 拉取关注流（或指定 UP 主空间）的图文 / 文字 / 转发帖子。
    /// - Parameters:
    ///   - hostMid: 传 nil 拉取全部关注的动态流；传具体 mid 拉取该 UP 主的帖子。
    ///   - offset: 分页游标，第一页传空字符串。
    static func getDynamicPosts(hostMid: UInt64? = nil, offset: String = "") async throws -> CommunityPostPage {
        await BiliHTTP.shared.ensureBuvid()
        let url: String
        let headers: [String: String]
        var baseParams: [(String, String)] = [
            ("features", "itemOpusStyle"),
            ("timezone_offset", "-480"),
            ("dm_img_list", "[]"),
            ("dm_img_str", "V2ViR0wgMS4wIChPcGVuR0wgRVMgMi4wIENocm9taXVtKQ"),
            ("dm_cover_img_str", "QU5HTEUgKEFwcGxlLCBBTkdMRSBNZXRhbCBSZW5kZXJlcjogQXBwbGUgTTIsIFVuc3BlY2lmaWVkIFZlcnNpb24pR29vZ2xlIEluYy4gKEFwcGxlKQ"),
            ("dm_img_inter", "{\"ds\":[],\"wh\":[0,0,0],\"of\":[0,0,0]}"),
        ]
        if let hostMid, hostMid > 0 {
            url = dynamicSpaceFeed
            baseParams.append(("host_mid", String(hostMid)))
            baseParams.append(("web_location", "333.999"))
            headers = BiliHTTP.browserHeaders(
                referer: "https://space.bilibili.com/\(hostMid)/dynamic",
                origin: "https://space.bilibili.com"
            )
        } else {
            url = dynamicAllFeed
            baseParams.append(("type", "all"))
            baseParams.append(("web_location", "333.1365"))
            headers = BiliHTTP.browserHeaders(
                referer: "https://t.bilibili.com/",
                origin: "https://t.bilibili.com"
            )
        }

        // 单页若全是纯视频投稿（DYNAMIC_TYPE_AV）被过滤掉，最多自动向后翻 3 页，避免误判为“暂无图文动态”。
        var currentOffset = offset
        var lastPage = CommunityPostPage(items: [], nextCursor: nil, hasMore: false)
        for _ in 0..<3 {
            var params = baseParams
            if !currentOffset.isEmpty { params.append(("offset", currentOffset)) }
            let data = try await BiliHTTP.shared.getWithWbi(url, params, headers: headers)
            try BiliHTTP.validateEnvelope(data)
            let page = parseBiliDynamicPosts(data)
            lastPage = page
            if !page.items.isEmpty || !page.hasMore { return page }
            guard let next = page.nextCursor, !next.isEmpty, next != currentOffset else { return page }
            currentOffset = next
        }
        return lastPage
    }

    /// 纯解析函数：从 `/x/polymer/web-dynamic/v1/feed/(all|space)` JSON 抽取图文、文字、转发、专栏动态。
    static func parseBiliDynamicPosts(_ data: Data) -> CommunityPostPage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let rawItems = payload["items"] as? [[String: Any]]
        else {
            return CommunityPostPage(items: [], nextCursor: nil, hasMore: false)
        }
        let hasMore = (payload["has_more"] as? Bool) ?? false
        let nextOffset = (payload["offset"] as? String) ?? ""

        let allowedTypes: Set<String> = [
            "DYNAMIC_TYPE_DRAW",
            "DYNAMIC_TYPE_WORD",
            "DYNAMIC_TYPE_FORWARD",
            "DYNAMIC_TYPE_ARTICLE",
        ]
        var posts: [CommunityPost] = []
        posts.reserveCapacity(rawItems.count)
        for item in rawItems {
            let type = item["type"] as? String ?? ""
            guard allowedTypes.contains(type) else { continue }
            guard let post = parseSingleBiliDynamic(item) else { continue }
            posts.append(post)
        }
        return CommunityPostPage(
            items: posts,
            nextCursor: nextOffset.isEmpty ? nil : nextOffset,
            hasMore: hasMore && !nextOffset.isEmpty)
    }

    private static func parseSingleBiliDynamic(_ item: [String: Any]) -> CommunityPost? {
        let id = (item["id_str"] as? String) ?? ""
        guard !id.isEmpty,
              let modules = item["modules"] as? [String: Any],
              let author = modules["module_author"] as? [String: Any]
        else { return nil }

        let authorName = (author["name"] as? String) ?? ""
        let faceRaw = (author["face"] as? String) ?? ""
        let authorID = (author["mid"] as? NSNumber)?.stringValue ?? (author["mid"] as? String) ?? ""
        let pubTime = (author["pub_time"] as? String) ?? ""

        let dyn = modules["module_dynamic"] as? [String: Any]
        let (text, images, video) = extractBiliDynamicBody(dyn)

        var quoted: CommunityPost.Quoted?
        var attachedVideo = video
        if let orig = item["orig"] as? [String: Any],
           let origModules = orig["modules"] as? [String: Any],
           let origAuthor = origModules["module_author"] as? [String: Any]
        {
            let origName = (origAuthor["name"] as? String) ?? ""
            let origDyn = origModules["module_dynamic"] as? [String: Any]
            let (origText, origImages, origVideo) = extractBiliDynamicBody(origDyn)
            if attachedVideo == nil { attachedVideo = origVideo }
            if !origText.isEmpty || !origImages.isEmpty {
                quoted = CommunityPost.Quoted(authorName: origName, text: origText, images: origImages)
            }
        }

        // 跳过既无正文也无图也无转发/视频的空条目。
        if text.isEmpty && images.isEmpty && quoted == nil && attachedVideo == nil { return nil }

        let stat = modules["module_stat"] as? [String: Any]
        let likeCount = ((stat?["like"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? 0
        let commentCount = ((stat?["comment"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? 0
        let forwardCount = ((stat?["forward"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? 0

        let basic = item["basic"] as? [String: Any]
        let commentIDRaw = (basic?["comment_id_str"] as? String) ?? id
        let commentOID = UInt64(commentIDRaw) ?? UInt64(id) ?? 0
        let itemType = (item["type"] as? String) ?? ""
        let defaultCommentType: Int = switch itemType {
        case "DYNAMIC_TYPE_DRAW": 11
        case "DYNAMIC_TYPE_ARTICLE": 12
        default: 17
        }
        let commentType = (basic?["comment_type"] as? NSNumber)?.intValue ?? defaultCommentType
        let commentTarget: CommunityPost.CommentTarget? = commentOID > 0
            ? .bilibili(oid: commentOID, type: commentType)
            : nil

        return CommunityPost(
            id: "bili-post-\(id)",
            platform: .bilibili,
            authorName: authorName,
            authorAvatar: BiliImage.url(faceRaw, BiliImage.faceExt),
            authorID: authorID,
            pubTimeText: pubTime,
            text: text,
            images: images,
            videoAttachment: attachedVideo,
            quoted: quoted,
            likeText: likeCount > 0 ? TwinFormat.num2w(likeCount) : "",
            commentText: commentCount > 0 ? TwinFormat.num2w(commentCount) : "",
            forwardText: forwardCount > 0 ? TwinFormat.num2w(forwardCount) : "",
            commentTarget: commentTarget)
    }

    private static func extractBiliDynamicBody(_ dyn: [String: Any]?) -> (text: String, images: [URL], video: VideoCardItem?) {
        guard let dyn else { return ("", [], nil) }
        var text = ((dyn["desc"] as? [String: Any])?["text"] as? String) ?? ""
        var images: [URL] = []
        var video: VideoCardItem?

        if let major = dyn["major"] as? [String: Any] {
            // 新版图文 Opus 结构
            if let opus = major["opus"] as? [String: Any] {
                let title = (opus["title"] as? String) ?? ""
                let summary = ((opus["summary"] as? [String: Any])?["text"] as? String) ?? ""
                if text.isEmpty {
                    text = [title, summary].filter { !$0.isEmpty }.joined(separator: "\n")
                } else if !title.isEmpty, !text.contains(title) {
                    text = "\(title)\n\(text)"
                }
                if let pics = opus["pics"] as? [[String: Any]] {
                    for pic in pics {
                        if let raw = pic["url"] as? String, let url = normalizeImageURL(raw) {
                            images.append(url)
                        }
                    }
                }
            }
            // 经典图文 Draw 结构
            if images.isEmpty, let draw = major["draw"] as? [String: Any], let items = draw["items"] as? [[String: Any]] {
                for pic in items {
                    if let raw = pic["src"] as? String, let url = normalizeImageURL(raw) {
                        images.append(url)
                    }
                }
            }
            // 专栏图文 Article 结构
            if let article = major["article"] as? [String: Any] {
                let title = (article["title"] as? String) ?? ""
                let desc = (article["desc"] as? String) ?? ""
                if text.isEmpty {
                    text = [title, desc].filter { !$0.isEmpty }.joined(separator: "\n")
                }
                if images.isEmpty, let covers = article["covers"] as? [String] {
                    images = covers.compactMap(normalizeImageURL)
                }
            }
            // 附带视频卡片（例如转发里引用的视频）
            if let archive = major["archive"] as? [String: Any],
               let bvid = archive["bvid"] as? String, !bvid.isEmpty
            {
                let title = (archive["title"] as? String) ?? ""
                let cover = (archive["cover"] as? String) ?? ""
                let duration = (archive["duration_text"] as? String) ?? ""
                video = VideoCardItem(
                    id: "post-av-\(bvid)",
                    cover: BiliImage.url(cover, BiliImage.horizontalExt),
                    title: title,
                    author: "",
                    viewCount: "",
                    danmakuCount: "",
                    rightBottomBadge: duration,
                    reason: "",
                    promotionMark: nil,
                    target: .video(bvid: bvid))
            }
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), images, video)
    }

    private static func normalizeImageURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") { return URL(string: "https:" + trimmed) }
        if trimmed.hasPrefix("http://") { return URL(string: "https://" + trimmed.dropFirst(7)) }
        return URL(string: trimmed)
    }
}

// MARK: - YouTube 社区图文帖子接口

extension YouTubeAPI {
    /// YouTube 频道「帖子 / Posts」标签页的 InnerTube browse params。
    static let channelPostsParams = "EgVwb3N0c_IGBAoCSgA%3D"

    /// 拉取单个 YouTube 频道的社区图文帖子。
    static func channelPosts(channelID: String, continuation: String? = nil) async throws -> CommunityPostPage {
        var body: [String: Any] = continuation.map { ["continuation": $0] } ?? ["browseId": channelID]
        if continuation == nil { body["params"] = channelPostsParams }
        let json = try await post("browse", body)
        return parseCommunityPosts(json, fallbackChannelID: channelID)
    }

    /// 拉取 YouTube 订阅流 / 常看频道聚合的社区图文帖子流。
    static func feedCommunityPosts(continuation: String? = nil) async throws -> CommunityPostPage {
        // 1. 先从订阅流（FEsubscriptions）或首页（FEwhat_to_watch）抓取内嵌社区帖子
        if let continuation {
            let json = try await post("browse", ["continuation": continuation])
            return parseCommunityPosts(json, fallbackChannelID: "")
        }
        var collected: [CommunityPost] = []
        var seen = Set<String>()
        var nextToken: String?

        if let subJson = try? await post("browse", ["browseId": "FEsubscriptions"]) {
            let page = parseCommunityPosts(subJson, fallbackChannelID: "")
            for item in page.items where seen.insert(item.id).inserted { collected.append(item) }
            nextToken = page.nextCursor
        }

        // 2. 结合用户常看 YouTube 频道的社区帖子标签页并发补充，保证随时能刷到丰富图文。
        let topChannelIDs = InterestStore.shared.currentProfile(.youtube).creatorAffinities
            .map(\.authorID)
            .filter { !$0.isEmpty }
            .prefix(5)

        if !topChannelIDs.isEmpty {
            let extra = await withTaskGroup(of: [CommunityPost].self) { group in
                for cid in topChannelIDs {
                    group.addTask {
                        (try? await Self.channelPosts(channelID: cid).items) ?? []
                    }
                }
                var out: [CommunityPost] = []
                for await batch in group { out.append(contentsOf: batch.prefix(4)) }
                return out
            }
            for item in extra where seen.insert(item.id).inserted { collected.append(item) }
        }

        return CommunityPostPage(items: collected, nextCursor: nextToken, hasMore: nextToken != nil)
    }

    /// 纯解析函数：从 YouTube InnerTube `browse` JSON 中提取所有 `backstagePostRenderer` / `sharedPostRenderer`。
    static func parseCommunityPosts(_ json: [String: Any], fallbackChannelID: String = "") -> CommunityPostPage {
        var posts: [CommunityPost] = []
        var seen = Set<String>()
        var continuation: String?
        let skipContinuationKeys: Set<String> = [
            "header", "topbar", "engagementPanel", "showEngagementPanelEndpoint",
        ]

        func walk(_ node: Any, allowContinuation: Bool) {
            if let dict = node as? [String: Any] {
                if let postDict = dict["backstagePostRenderer"] as? [String: Any] {
                    if let post = parseBackstagePost(postDict, fallbackChannelID: fallbackChannelID),
                       seen.insert(post.id).inserted
                    {
                        posts.append(post)
                    }
                }
                if allowContinuation,
                   continuation == nil,
                   let cont = dict["continuationItemRenderer"] as? [String: Any],
                   let ep = cont["continuationEndpoint"] as? [String: Any],
                   let cmd = ep["continuationCommand"] as? [String: Any],
                   let token = cmd["token"] as? String, !token.isEmpty
                {
                    continuation = token
                }
                for (key, value) in dict {
                    walk(value, allowContinuation: allowContinuation && !skipContinuationKeys.contains(key))
                }
            } else if let array = node as? [Any] {
                for element in array { walk(element, allowContinuation: allowContinuation) }
            }
        }
        walk(json, allowContinuation: true)
        return CommunityPostPage(items: posts, nextCursor: continuation, hasMore: continuation != nil)
    }

    private static func parseBackstagePost(_ dict: [String: Any], fallbackChannelID: String) -> CommunityPost? {
        let postID = (dict["postId"] as? String) ?? ""
        guard !postID.isEmpty else { return nil }

        let authorName = ytText(dict["authorText"])
        let authorAvatarRaw = ytBestThumbnail(dict["authorThumbnail"])
        let authorID = ((dict["authorEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
            ?? fallbackChannelID
        let pubTime = ytText(dict["publishedTimeText"])
        let bodyText = ytText(dict["contentText"])

        var images: [URL] = []
        var polls: [String] = []
        var video: VideoCardItem?

        if let attachment = dict["backstageAttachment"] as? [String: Any] {
            if let imgRenderer = attachment["backstageImageRenderer"] as? [String: Any],
               let raw = ytBestThumbnail(imgRenderer["image"]),
               let url = ytNormalizeURL(raw)
            {
                images.append(url)
            }
            if let multi = attachment["postMultiImageRenderer"] as? [String: Any],
               let list = multi["images"] as? [[String: Any]]
            {
                for entry in list {
                    if let imgRenderer = entry["backstageImageRenderer"] as? [String: Any],
                       let raw = ytBestThumbnail(imgRenderer["image"]),
                       let url = ytNormalizeURL(raw)
                    {
                        images.append(url)
                    }
                }
            }
            if let poll = attachment["pollRenderer"] as? [String: Any],
               let choices = poll["choices"] as? [[String: Any]]
            {
                polls = choices.map { ytText($0["text"]) }.filter { !$0.isEmpty }
            }
            if let vid = attachment["videoRenderer"] as? [String: Any],
               let vidID = vid["videoId"] as? String, !vidID.isEmpty
            {
                let vTitle = ytText(vid["title"])
                let vThumb = ytBestThumbnail(vid["thumbnail"]).flatMap(ytNormalizeURL)
                let vDur = ytText(vid["lengthText"])
                video = VideoCardItem(
                    id: "yt-post-vid-\(vidID)",
                    cover: vThumb,
                    title: vTitle,
                    author: authorName,
                    viewCount: ytText(vid["shortViewCountText"]),
                    danmakuCount: "",
                    rightBottomBadge: vDur,
                    reason: "",
                    promotionMark: nil,
                    target: .youtube(id: vidID))
            }
        }

        if bodyText.isEmpty && images.isEmpty && polls.isEmpty && video == nil { return nil }

        let likes = ytText(dict["voteCount"])
        var comments = ""
        var browseID: String?
        var browseParams: String?
        if let buttons = dict["actionButtons"] as? [String: Any],
           let actionBar = buttons["commentActionButtonsRenderer"] as? [String: Any],
           let replyBtn = actionBar["replyButton"] as? [String: Any],
           let btn = replyBtn["buttonRenderer"] as? [String: Any]
        {
            comments = ytText(btn["text"])
            if let ep = (btn["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any] {
                browseID = ep["browseId"] as? String
                browseParams = ep["params"] as? String
            }
        }
        if browseID == nil,
           let runs = (dict["publishedTimeText"] as? [String: Any])?["runs"] as? [[String: Any]],
           let first = runs.first,
           let ep = (first["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
        {
            browseID = ep["browseId"] as? String
            browseParams = ep["params"] as? String
        }

        return CommunityPost(
            id: "yt-post-\(postID)",
            platform: .youtube,
            authorName: authorName,
            authorAvatar: authorAvatarRaw.flatMap(ytNormalizeURL),
            authorID: authorID,
            pubTimeText: pubTime,
            text: bodyText,
            images: images,
            pollChoices: polls,
            videoAttachment: video,
            likeText: likes,
            commentText: comments,
            commentTarget: .youtube(postID: postID, browseID: browseID, params: browseParams))
    }

    struct PostCommentsPage: Sendable {
        var comments: [YouTubeComment]
        var nextContinuation: String?
        var nextUseBrowse: Bool
        var countText: String
    }

    /// 拉取 YouTube 社区帖子的首批评论（自动跟随详情页里的 comment-item-section continuation）。
    static func postCommentsInitial(postID: String, browseID: String?, params: String?) async throws -> PostCommentsPage {
        var body: [String: Any] = ["browseId": browseID ?? "FEpost_detail"]
        if let params, !params.isEmpty { body["params"] = params }
        let json = try await post("browse", body)
        let first = parsePostCommentsResponse(json)
        if !first.comments.isEmpty { return first }
        if let token = first.nextContinuation {
            let page = try await postCommentsPage(continuation: token, useBrowse: first.nextUseBrowse)
            return PostCommentsPage(
                comments: page.comments,
                nextContinuation: page.nextContinuation,
                nextUseBrowse: page.nextUseBrowse,
                countText: page.countText.isEmpty ? first.countText : page.countText)
        }
        return first
    }

    /// 拉取 YouTube 社区帖子评论的下一页。
    static func postCommentsPage(continuation: String, useBrowse: Bool) async throws -> PostCommentsPage {
        let primary = useBrowse ? "browse" : "next"
        let json = try await post(primary, ["continuation": continuation])
        let parsed = parsePostCommentsResponse(json)
        if !parsed.comments.isEmpty || parsed.nextContinuation != nil { return parsed }
        // 若主接口无评论返回，回退尝试另一个 InnerTube 端点。
        let fallback = useBrowse ? "next" : "browse"
        if let fbJson = try? await post(fallback, ["continuation": continuation]) {
            return parsePostCommentsResponse(fbJson)
        }
        return parsed
    }

    /// 纯解析函数：从 YouTube 帖子详情/评论分页 JSON 提取评论列表（兼容新版 commentEntityPayload 与旧版 commentRenderer）。
    static func parsePostCommentsResponse(_ json: [String: Any]) -> PostCommentsPage {
        var comments: [YouTubeComment] = []
        var seen = Set<String>()
        var nextToken: String?
        var nextUseBrowse = false
        var countText = ""

        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let payload = dict["commentEntityPayload"] as? [String: Any] {
                    let props = payload["properties"] as? [String: Any] ?? [:]
                    let author = payload["author"] as? [String: Any] ?? [:]
                    let toolbar = payload["toolbar"] as? [String: Any] ?? [:]
                    let cid = (props["commentId"] as? String) ?? UUID().uuidString
                    if seen.insert(cid).inserted {
                        comments.append(YouTubeComment(
                            id: cid,
                            author: (author["displayName"] as? String) ?? "",
                            avatar: (author["avatarThumbnailUrl"] as? String) ?? "",
                            text: ((props["content"] as? [String: Any])?["content"] as? String) ?? "",
                            published: (props["publishedTime"] as? String) ?? "",
                            likes: (toolbar["likeCountNotliked"] as? String) ?? "",
                            replies: (toolbar["replyCount"] as? String) ?? ""))
                    }
                }
                if let legacy = dict["commentRenderer"] as? [String: Any] {
                    let cid = (legacy["commentId"] as? String) ?? UUID().uuidString
                    if seen.insert(cid).inserted {
                        comments.append(YouTubeComment(
                            id: cid,
                            author: ytText(legacy["authorText"]),
                            avatar: ytBestThumbnail(legacy["authorThumbnail"]) ?? "",
                            text: ytText(legacy["contentText"]),
                            published: ytText(legacy["publishedTimeText"]),
                            likes: ytText(legacy["voteCount"]),
                            replies: ""))
                    }
                }
                if let header = dict["commentsHeaderRenderer"] as? [String: Any], countText.isEmpty {
                    let t = ytText(header["countText"])
                    if !t.isEmpty { countText = t }
                }
                if let cont = dict["continuationItemRenderer"] as? [String: Any],
                   let ep = cont["continuationEndpoint"] as? [String: Any],
                   let cmd = ep["continuationCommand"] as? [String: Any],
                   let token = cmd["token"] as? String, !token.isEmpty
                {
                    nextToken = token
                    let req = (cmd["request"] as? String) ?? ""
                    nextUseBrowse = req.contains("BROWSE")
                }
                for value in dict.values { walk(value) }
            } else if let array = node as? [Any] {
                for element in array { walk(element) }
            }
        }
        walk(json)
        return PostCommentsPage(
            comments: comments,
            nextContinuation: nextToken,
            nextUseBrowse: nextUseBrowse,
            countText: countText)
    }

    private static func ytText(_ value: Any?) -> String {
        guard let dict = value as? [String: Any] else { return "" }
        if let simple = dict["simpleText"] as? String { return simple }
        if let runs = dict["runs"] as? [[String: Any]] {
            return runs.compactMap { $0["text"] as? String }.joined()
        }
        return ""
    }

    private static func ytBestThumbnail(_ value: Any?) -> String? {
        guard let dict = value as? [String: Any],
              let list = dict["thumbnails"] as? [[String: Any]],
              let url = list.last?["url"] as? String, !url.isEmpty
        else { return nil }
        return url
    }

    private static func ytNormalizeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed.hasPrefix("//") ? "https:" + trimmed : trimmed)
    }
}
