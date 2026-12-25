import Foundation

// 评论，移植自 wiliwili `video_detail_result.h` 的 VideoComment* 与 `user_result.h` 的 UserCommentResult。

/// 对应 `UserCommentResult`。
struct CommentMember: Decodable, Sendable, Hashable {
    var mid = ""
    var uname = ""
    var avatar = ""
    var level = 0
    /// 大会员昵称颜色（如 #FB7299），空表示普通颜色。
    var nicknameColor = ""
    /// 自定义数据：是否为本视频 UP 主（由外层根据 upper.mid 标记）。
    var isUploader = false

    enum CodingKeys: String, CodingKey { case mid, uname, avatar, level_info, vip }
    enum LevelKeys: String, CodingKey { case current_level }
    enum VipKeys: String, CodingKey { case nickname_color }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mid = c.string(.mid)
        uname = c.string(.uname)
        avatar = c.string(.avatar)
        if let l = try? c.nestedContainer(keyedBy: LevelKeys.self, forKey: .level_info) { level = l.int(.current_level) }
        if let v = try? c.nestedContainer(keyedBy: VipKeys.self, forKey: .vip) { nicknameColor = v.string(.nickname_color) }
    }
}

/// 对应 `VideoCommentResult`：一条评论（以及它下面预览的几条回复）。
struct Comment: Decodable, Sendable, Hashable, Identifiable {
    var rpid: UInt64 = 0
    var ctime = 0
    var member: CommentMember
    var message = ""
    var pictures: [String] = []
    var replies: [Comment] = []
    var rcount = 0
    var like = 0
    /// 1 表示自己点过赞。
    var action = 0
    /// 例如“IP属地：湖南”。
    var location = ""
    /// 例如“共192条回复”。
    var subReplyEntryText = ""
    /// 自定义数据：是否置顶。
    var top = false

    var id: UInt64 { rpid }

    struct Picture: Decodable {
        var img_src: String?
    }
    enum CodingKeys: String, CodingKey { case rpid, ctime, member, content, replies, rcount, like, action, reply_control }
    enum ContentKeys: String, CodingKey { case message, pictures }
    enum ControlKeys: String, CodingKey { case location, sub_reply_entry_text }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rpid = c.uint64(.rpid)
        ctime = c.int(.ctime)
        member = try c.decode(CommentMember.self, forKey: .member)
        if let content = try? c.nestedContainer(keyedBy: ContentKeys.self, forKey: .content) {
            message = content.string(.message)
            let pics: [Picture] = content.list(.pictures)
            pictures = pics.compactMap(\.img_src).filter { !$0.isEmpty }
        }
        replies = c.list(.replies)
        rcount = c.int(.rcount)
        like = c.int(.like)
        action = c.int(.action)
        if let ctl = try? c.nestedContainer(keyedBy: ControlKeys.self, forKey: .reply_control) {
            location = ctl.string(.location)
            subReplyEntryText = ctl.string(.sub_reply_entry_text)
        }
    }
}

extension Comment {
    /// 自己是否点过赞（action：0 无、1 赞、2 踩）。
    var isLiked: Bool { action == 1 }

    /// 点一下“赞”之后的样子：没赞过（或踩过）→ 已赞、计数加一；已赞 → 取消、计数减一（不低于 0）。
    func togglingLike() -> Comment {
        var copy = self
        if isLiked {
            copy.action = 0
            copy.like = max(0, like - 1)
        } else {
            copy.action = 1
            copy.like = like + 1
        }
        return copy
    }

    /// 评论里图片的原图地址（列表里显示的是裁成方形的缩略图，查看时用原图）。
    var pictureURLs: [URL] { pictures.compactMap { BiliImage.url($0, "") } }
}

/// 图片查看器的状态：一组图片和当前看到第几张。
struct ImageViewerState: Equatable {
    var urls: [URL]
    private(set) var index: Int

    init(urls: [URL], index: Int) {
        self.urls = urls
        self.index = min(max(0, index), max(0, urls.count - 1))
    }

    var current: URL? { urls.indices.contains(index) ? urls[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < urls.count - 1 }

    /// 往后 / 往前翻；到头就停住，不循环。
    mutating func step(_ delta: Int) {
        index = min(max(0, index + delta), max(0, urls.count - 1))
    }
}

/// 对应 `VideoCommentResultWrapper`。
struct CommentPage: Decodable, Sendable {
    var replies: [Comment] = []
    var topReplies: [Comment] = []
    var allCount = 0
    var next = 0
    /// WBI 评论接口的新版游标（`cursor.pagination_reply.next_offset`）。
    var nextOffset = ""
    var isEnd = true
    var upperMid: UInt64 = 0

    enum CodingKeys: String, CodingKey { case replies, top_replies, cursor, upper }
    enum CursorKeys: String, CodingKey { case all_count, next, is_end, pagination_reply }
    enum PaginationKeys: String, CodingKey { case next_offset }
    enum UpperKeys: String, CodingKey { case mid }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        replies = c.list(.replies)
        topReplies = c.list(.top_replies)
        if let cur = try? c.nestedContainer(keyedBy: CursorKeys.self, forKey: .cursor) {
            allCount = cur.int(.all_count)
            next = cur.int(.next)
            isEnd = cur.bool(.is_end)
            if let pr = try? cur.nestedContainer(keyedBy: PaginationKeys.self, forKey: .pagination_reply) {
                nextOffset = pr.string(.next_offset)
            }
        }
        if let up = try? c.nestedContainer(keyedBy: UpperKeys.self, forKey: .upper) { upperMid = up.uint64(.mid) }
        // 与上游一致：标记置顶评论与 UP 主评论。
        for i in topReplies.indices { topReplies[i].top = true }
        let upper = String(upperMid)
        func mark(_ list: inout [Comment]) {
            for i in list.indices {
                list[i].member.isUploader = list[i].member.mid == upper
                mark(&list[i].replies)
            }
        }
        mark(&topReplies)
        mark(&replies)
    }
}

extension BiliAPI {
    static let comment = apiBase + "/x/v2/reply/wbi/main"

    /// 构造 WBI 评论接口所需的 `pagination_str` 参数 JSON。
    static func commentPaginationJSON(offset: String) -> String {
        let payload = ["offset": offset]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
            let text = String(data: data, encoding: .utf8)
        else { return #"{"offset":""}"# }
        return text
    }

    /// 评论列表（WBI 签名 + `pagination_str` 游标分页）。
    /// - mode：3 热门，2 按时间；type：1 视频。
    static func getComments(oid: UInt64, paginationOffset: String, mode: Int, type: Int = 1) async throws -> CommentPage {
        try await BiliHTTP.shared.getResultWithWbi(
            comment,
            [
                ("mode", String(mode)),
                ("oid", String(oid)),
                ("pagination_str", commentPaginationJSON(offset: paginationOffset)),
                ("plat", "1"),
                ("type", String(type)),
                ("web_location", "1315875"),
            ])
    }

    /// 兼容旧签名：第 1 页（`next == 0`）自动走 `pagination_str`，后续页带 `next` 并走 WBI 签名。
    static func getComments(oid: UInt64, next: Int, mode: Int, type: Int = 1) async throws -> CommentPage {
        if next == 0 {
            return try await getComments(oid: oid, paginationOffset: "", mode: mode, type: type)
        }
        return try await BiliHTTP.shared.getResultWithWbi(
            comment,
            [
                ("mode", String(mode)),
                ("next", String(next)),
                ("oid", String(oid)),
                ("plat", "1"),
                ("type", String(type)),
                ("web_location", "1315875"),
            ])
    }
}
