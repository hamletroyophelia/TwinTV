import Foundation

/// 图文帖子。公开版通过哔哩哔哩动态展示帖子，YouTube 社区入口留在官网。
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
